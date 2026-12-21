-- Chat + push alerts in one go. Paste into Supabase > SQL Editor > New query > Run. Safe to run again.
create table if not exists public.messages (
  id bigint generated always as identity primary key,
  group_code text not null,
  from_id uuid not null references public.board(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 300),
  at timestamptz not null default now()
);
create index if not exists messages_group on public.messages (group_code, id desc);
alter table public.messages enable row level security;
revoke all on public.messages from anon, authenticated;

-- Send a message to your own group. Returns its id, or null if refused (at most 10 a minute per person).
create or replace function public.send_message(p_id uuid, p_secret uuid, p_body text)
returns bigint language plpgsql security definer set search_path = public as $$
declare g text; n bigint; b text := trim(coalesce(p_body, ''));
begin
  select group_code into g from board where id = p_id and secret = p_secret;
  if g is null or char_length(b) not between 1 and 300 then return null; end if;
  if (select count(*) from messages where from_id = p_id and at > now() - interval '1 minute') >= 10 then return null; end if;
  insert into messages (group_code, from_id, body) values (g, p_id, b) returning id into n;
  delete from messages where group_code = g and id not in (select m.id from messages m where m.group_code = g order by m.id desc limit 200);
  return n;
end $$;

-- The last 80 messages of your own group. Only members can read them.
create or replace function public.get_messages(p_id uuid, p_secret uuid)
returns table (id bigint, from_id uuid, nickname text, body text, at timestamptz)
language sql security definer set search_path = public as $$
  select m.id, m.from_id, b.nickname, m.body, m.at from messages m join board b on b.id = m.from_id
  where m.group_code = (select x.group_code from board x where x.id = p_id and x.secret = p_secret)
  order by m.id desc limit 80;
$$;

-- Take back one of your own messages.
create or replace function public.delete_message(p_id uuid, p_secret uuid, p_msg bigint) returns void
language sql security definer set search_path = public as $$
  delete from messages where id = p_msg and from_id = (select x.id from board x where x.id = p_id and x.secret = p_secret);
$$;

grant execute on function public.send_message(uuid, uuid, text), public.get_messages(uuid, uuid),
  public.delete_message(uuid, uuid, bigint) to anon, authenticated;
notify pgrst, 'reload schema';

-- Needs the "push" Edge Function (see supabase/functions/push/index.ts).
create extension if not exists pg_net;
create extension if not exists pg_cron;

-- Server-only settings: VAPID keys (made by the push function) and the secret the database uses to call it.
create table if not exists public.push_keys (id int primary key check (id = 1), pub text not null, priv jsonb not null);
create table if not exists public.push_hook (id int primary key check (id = 1), secret uuid not null default gen_random_uuid());
insert into public.push_hook (id) values (1) on conflict do nothing;

create table if not exists public.push_subs (
  id uuid primary key default gen_random_uuid(),
  secret uuid not null default gen_random_uuid(),
  entry_id uuid references public.board(id) on delete set null,
  sub jsonb not null check (length(sub::text) < 2000),
  tz int not null default 0 check (tz between -840 and 840),
  hour int not null default 20 check (hour between 0 and 23),
  habit text check (char_length(habit) <= 30),
  streak int not null default 0,
  last_day date,
  last_sent date,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_entry on public.push_subs (entry_id);
create table if not exists public.nudge_log (from_id uuid, to_id uuid, day date, primary key (from_id, to_id, day));
alter table public.push_keys enable row level security;
alter table public.push_hook enable row level security;
alter table public.push_subs enable row level security;
alter table public.nudge_log enable row level security;
revoke all on public.push_keys, public.push_hook, public.push_subs, public.nudge_log from anon, authenticated;

-- Public VAPID key for the app (null until the push function has made the keys).
create or replace function public.get_vapid() returns text
language sql security definer set search_path = public as $$ select pub from push_keys where id = 1 $$;

-- Save or replace this phone's subscription. Returns {id, secret} (reuse them on later calls).
create or replace function public.save_push(p_id uuid, p_secret uuid, p_sub jsonb, p_tz int, p_hour int)
returns table (id uuid, secret uuid) language plpgsql security definer set search_path = public as $$
begin
  if p_sub->>'endpoint' not like 'https://%' then return; end if;
  if p_id is not null and exists (select 1 from push_subs s where s.id = p_id and s.secret = p_secret) then
    update push_subs s set sub = p_sub, tz = p_tz, hour = p_hour where s.id = p_id;
    return query select p_id, p_secret;
  else
    delete from push_subs s where s.sub->>'endpoint' = p_sub->>'endpoint';
    return query insert into push_subs (sub, tz, hour) values (p_sub, p_tz, p_hour) returning push_subs.id, push_subs.secret;
  end if;
end $$;

-- Keep the server up to date with your streak (and link to your leaderboard entry for reactions and nudges).
create or replace function public.push_state(p_id uuid, p_secret uuid, p_habit text, p_streak int, p_last_day date, p_tz int, p_hour int,
  p_entry uuid, p_entry_secret uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update push_subs s set habit = left(p_habit, 30), streak = greatest(0, least(p_streak, 100000)), last_day = p_last_day,
    tz = greatest(-840, least(p_tz, 840)), hour = greatest(0, least(p_hour, 23)),
    entry_id = (select b.id from board b where b.id = p_entry and b.secret = p_entry_secret)
  where s.id = p_id and s.secret = p_secret;
end $$;

create or replace function public.drop_push(p_id uuid, p_secret uuid) returns void
language sql security definer set search_path = public as $$ delete from push_subs where id = p_id and secret = p_secret $$;

-- Calls the push function.
create or replace function public.push_call(p_body jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform net.http_post(url := 'https://ywrnexnetimblqozhxzw.supabase.co/functions/v1/push', body := p_body,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-hook', (select secret::text from push_hook where id = 1)));
end $$;
revoke all on function public.push_call(jsonb) from public, anon, authenticated;

-- Nudge a friend (once a day per friend).
create or replace function public.push_nudge(p_from uuid, p_secret uuid, p_to uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare n text;
begin
  select a.nickname into n from board a join board b on a.group_code = b.group_code
    where a.id = p_from and a.secret = p_secret and b.id = p_to and a.id <> b.id;
  if n is null or not exists (select 1 from push_subs where entry_id = p_to) then return false; end if;
  insert into nudge_log values (p_from, p_to, current_date) on conflict do nothing;
  if not found then return false; end if;
  perform push_call(jsonb_build_object('type', 'nudge', 'to', p_to, 'from', n));
  return true;
end $$;

-- Tell the friend when someone reacts to them.
create or replace function public.push_on_reaction() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform push_call(jsonb_build_object('type', 'reaction', 'to', new.entry_id, 'emoji', new.emoji,
    'from', (select nickname from board where id = new.from_id)));
  return new;
end $$;
drop trigger if exists push_on_reaction on public.reactions;
create trigger push_on_reaction after insert on public.reactions for each row execute function public.push_on_reaction();

-- Who should get the evening reminder this hour (used by the push function).
create or replace function public.push_due() returns table (id uuid, sub jsonb, streak int, habit text, today date)
language sql security definer set search_path = public as $$
  select s.id, s.sub, s.streak, s.habit, (now() at time zone 'utc' + make_interval(mins => s.tz))::date
  from push_subs s
  where extract(hour from now() at time zone 'utc' + make_interval(mins => s.tz)) = s.hour
    and s.last_day is distinct from (now() at time zone 'utc' + make_interval(mins => s.tz))::date
    and s.last_sent is distinct from (now() at time zone 'utc' + make_interval(mins => s.tz))::date
  limit 5000;
$$;
revoke all on function public.push_due() from public, anon, authenticated;

grant execute on function public.get_vapid(), public.save_push(uuid, uuid, jsonb, int, int),
  public.push_state(uuid, uuid, text, int, date, int, int, uuid, uuid), public.drop_push(uuid, uuid),
  public.push_nudge(uuid, uuid, uuid) to anon, authenticated;
grant execute on function public.push_due(), public.push_call(jsonb) to service_role;
grant all on public.push_keys, public.push_hook, public.push_subs to service_role;

-- Every hour, at minute 2.
select cron.schedule('streak-push', '2 * * * *', $c$ select public.push_call('{"type":"cron"}'::jsonb) $c$);
notify pgrst, 'reload schema';

-- Tell the group about new chat messages (at most one alert a minute per group).
create or replace function public.push_on_message() returns trigger
language plpgsql security definer set search_path = public as $$
declare ids jsonb;
begin
  if exists (select 1 from messages where group_code = new.group_code and id <> new.id and at > now() - interval '1 minute') then return new; end if;
  select jsonb_agg(b.id) into ids from (select id from board where group_code = new.group_code and id <> new.from_id limit 50) b
    where exists (select 1 from push_subs s where s.entry_id = b.id);
  if ids is not null then
    perform push_call(jsonb_build_object('type', 'chat', 'to', ids, 'text', left(new.body, 120),
      'from', (select nickname from board where id = new.from_id)));
  end if;
  return new;
end $$;
drop trigger if exists push_on_message on public.messages;
create trigger push_on_message after insert on public.messages for each row execute function public.push_on_message();
notify pgrst, 'reload schema';
