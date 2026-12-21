-- Streak friends leaderboard. Paste this whole file into Supabase > SQL Editor > New query > Run.
-- The table is locked (RLS on, no policies). The app can only use the four functions below,
-- so nobody can read secrets or change someone else's entry.

create table if not exists public.board (
  id uuid primary key default gen_random_uuid(),
  secret uuid not null default gen_random_uuid(),
  group_code text not null check (char_length(group_code) between 4 and 20),
  nickname text not null check (char_length(nickname) between 1 and 24),
  habit text check (char_length(habit) <= 30),
  color text check (color ~ '^#[0-9a-fA-F]{6}$'),
  streak int not null default 0 check (streak between 0 and 100000),
  best int not null default 0 check (best between 0 and 100000),
  weekly boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists board_group_idx on public.board (group_code);
alter table public.board enable row level security;
revoke all on public.board from anon, authenticated;

create or replace function public.join_board(p_group text, p_nick text)
returns table (id uuid, secret uuid) language sql security definer set search_path = public as $$
  insert into board (group_code, nickname) values (upper(trim(p_group)), trim(p_nick))
  returning board.id, board.secret;
$$;

create or replace function public.update_board(p_id uuid, p_secret uuid, p_nick text, p_habit text,
  p_color text, p_streak int, p_best int, p_weekly boolean)
returns void language sql security definer set search_path = public as $$
  update board set nickname = trim(p_nick), habit = p_habit, color = p_color, streak = p_streak,
    best = p_best, weekly = p_weekly, updated_at = now()
  where id = p_id and secret = p_secret;
$$;

create or replace function public.get_board(p_group text)
returns table (id uuid, nickname text, habit text, color text, streak int, best int, weekly boolean, updated_at timestamptz)
language sql security definer set search_path = public as $$
  select id, nickname, habit, color, streak, best, weekly, updated_at from board
  where group_code = upper(trim(p_group)) order by streak desc, best desc, updated_at desc limit 100;
$$;

create or replace function public.leave_board(p_id uuid, p_secret uuid)
returns void language sql security definer set search_path = public as $$
  delete from board where id = p_id and secret = p_secret;
$$;

grant execute on function public.join_board(text, text), public.update_board(uuid, uuid, text, text, text, int, int, boolean),
  public.get_board(text), public.leave_board(uuid, uuid) to anon, authenticated;

-- Done-today support (same as supabase-nudges.sql)
alter table public.board add column if not exists last_day date;

create or replace function public.update_board2(p_id uuid, p_secret uuid, p_nick text, p_habit text,
  p_color text, p_streak int, p_best int, p_weekly boolean, p_last_day date)
returns void language sql security definer set search_path = public as $$
  update board set nickname = trim(p_nick), habit = p_habit, color = p_color, streak = p_streak,
    best = p_best, weekly = p_weekly, last_day = p_last_day, updated_at = now()
  where id = p_id and secret = p_secret;
$$;

drop function if exists public.get_board(text);
create function public.get_board(p_group text)
returns table (id uuid, nickname text, habit text, color text, streak int, best int, weekly boolean,
  updated_at timestamptz, last_day date)
language sql security definer set search_path = public as $$
  select id, nickname, habit, color, streak, best, weekly, updated_at, last_day from board
  where group_code = upper(trim(p_group)) order by streak desc, best desc, updated_at desc limit 100;
$$;

grant execute on function public.update_board2(uuid, uuid, text, text, text, int, int, boolean, date),
  public.get_board(text) to anon, authenticated;

-- Reactions (same as supabase-reactions.sql)
create table if not exists public.reactions (
  entry_id uuid not null references public.board(id) on delete cascade,
  from_id uuid not null references public.board(id) on delete cascade,
  emoji text not null check (emoji in ('🔥','💪','👏')),
  day date not null,
  primary key (entry_id, from_id, emoji, day)
);
alter table public.reactions enable row level security;
revoke all on public.reactions from anon, authenticated;

-- Toggle a reaction. Only works if the sender's secret matches and both are in the same group.
create or replace function public.react(p_from uuid, p_secret uuid, p_to uuid, p_emoji text, p_day date)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if p_from = p_to or not exists (
    select 1 from board a join board b on a.group_code = b.group_code
    where a.id = p_from and a.secret = p_secret and b.id = p_to) then
    return false;
  end if;
  delete from reactions where entry_id = p_to and from_id = p_from and emoji = p_emoji and day = p_day;
  if found then return false; end if;
  insert into reactions (entry_id, from_id, emoji, day) values (p_to, p_from, p_emoji, p_day);
  return true;
end $$;

-- Today's reaction counts for a group, and which ones are yours.
create or replace function public.get_reactions(p_group text, p_day date, p_me uuid)
returns table (entry_id uuid, emoji text, n int, mine boolean)
language sql security definer set search_path = public as $$
  select r.entry_id, r.emoji, count(*)::int, bool_or(r.from_id = p_me)
  from reactions r join board b on b.id = r.entry_id
  where b.group_code = upper(trim(p_group)) and r.day = p_day
  group by r.entry_id, r.emoji;
$$;

grant execute on function public.react(uuid, uuid, uuid, text, date),
  public.get_reactions(text, date, uuid) to anon, authenticated;
notify pgrst, 'reload schema';

-- Profile pictures (same as supabase-avatars.sql)
alter table public.board add column if not exists avatar text;
alter table public.board drop constraint if exists board_avatar_check;
alter table public.board add constraint board_avatar_check
  check (avatar is null or (avatar like 'data:image/jpeg;base64,%' and length(avatar) < 40000));

create or replace function public.set_avatar(p_id uuid, p_secret uuid, p_avatar text)
returns void language sql security definer set search_path = public as $$
  update board set avatar = nullif(p_avatar, '') where id = p_id and secret = p_secret;
$$;

drop function if exists public.get_board(text);
create function public.get_board(p_group text)
returns table (id uuid, nickname text, habit text, color text, streak int, best int, weekly boolean,
  updated_at timestamptz, last_day date, avatar text)
language sql security definer set search_path = public as $$
  select id, nickname, habit, color, streak, best, weekly, updated_at, last_day, avatar from board
  where group_code = upper(trim(p_group)) order by streak desc, best desc, updated_at desc limit 100;
$$;

grant execute on function public.set_avatar(uuid, uuid, text), public.get_board(text) to anon, authenticated;
notify pgrst, 'reload schema';

-- Group streak + photo check-ins (same as supabase-group.sql)
alter table public.board add column if not exists joined_at date not null default current_date;

create table if not exists public.checkins (
  entry_id uuid not null references public.board(id) on delete cascade,
  day date not null,
  photo text check (photo is null or (photo like 'data:image/jpeg;base64,%' and length(photo) < 90000)),
  primary key (entry_id, day)
);
alter table public.checkins enable row level security;
revoke all on public.checkins from anon, authenticated;

-- Replace your logged days from p_from onwards with p_days (keeps photos on days that stay).
create or replace function public.sync_days(p_id uuid, p_secret uuid, p_from date, p_days date[])
returns void language plpgsql security definer set search_path = public as $$
begin
  if cardinality(p_days) > 400 or not exists (select 1 from board where id = p_id and secret = p_secret) then return; end if;
  delete from checkins where entry_id = p_id and day >= p_from and not (day = any(p_days));
  insert into checkins (entry_id, day) select p_id, d from unnest(p_days) d where d >= p_from on conflict do nothing;
end $$;

-- Attach (or remove, with '') a photo to one of your recent days.
create or replace function public.set_checkin_photo(p_id uuid, p_secret uuid, p_day date, p_photo text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_day not between current_date - 2 and current_date + 1
     or not exists (select 1 from board where id = p_id and secret = p_secret) then return; end if;
  insert into checkins (entry_id, day, photo) values (p_id, p_day, nullif(p_photo, ''))
  on conflict (entry_id, day) do update set photo = excluded.photo;
end $$;

-- Who logged which days (for the group streak).
create or replace function public.get_group_days(p_group text, p_from date)
returns table (entry_id uuid, joined_at date, day date)
language sql security definer set search_path = public as $$
  select b.id, b.joined_at, c.day from board b
  left join checkins c on c.entry_id = b.id and c.day >= p_from
  where b.group_code = upper(trim(p_group)) limit 20000;
$$;

-- Photo check-ins for one day.
create or replace function public.get_photos(p_group text, p_day date)
returns table (entry_id uuid, nickname text, photo text)
language sql security definer set search_path = public as $$
  select b.id, b.nickname, c.photo from checkins c join board b on b.id = c.entry_id
  where b.group_code = upper(trim(p_group)) and c.day = p_day and c.photo is not null limit 100;
$$;

grant execute on function public.sync_days(uuid, uuid, date, date[]), public.set_checkin_photo(uuid, uuid, date, text),
  public.get_group_days(text, date), public.get_photos(text, date) to anon, authenticated;
notify pgrst, 'reload schema';

create table if not exists public.challenges (
  id bigint generated always as identity primary key,
  group_code text not null,
  name text not null check (length(name) between 1 and 40),
  start_day date not null,
  days int not null check (days in (7, 14, 21, 30)),
  created_by uuid references public.board(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists challenges_group on public.challenges (group_code, start_day desc);
alter table public.challenges enable row level security;
revoke all on public.challenges from anon, authenticated;

-- Start a challenge for your group (only when none is running). Returns true if started.
create or replace function public.start_challenge(p_id uuid, p_secret uuid, p_name text, p_days int)
returns boolean language plpgsql security definer set search_path = public as $$
declare g text;
begin
  select group_code into g from board where id = p_id and secret = p_secret;
  if g is null or p_days not in (7, 14, 21, 30) or length(trim(coalesce(p_name, ''))) not between 1 and 40 then return false; end if;
  perform pg_advisory_xact_lock(hashtext(g));
  if exists (select 1 from challenges where group_code = g and start_day + days > current_date) then return false; end if;
  insert into challenges (group_code, name, start_day, days, created_by) values (g, trim(p_name), current_date, p_days, p_id);
  return true;
end $$;

-- The group's latest challenge (running, or finished in the last 7 days).
create or replace function public.get_challenge(p_group text)
returns table (id bigint, name text, start_day date, days int, created_by uuid)
language sql security definer set search_path = public as $$
  select c.id, c.name, c.start_day, c.days, c.created_by from challenges c
  where c.group_code = upper(trim(p_group)) and c.start_day + c.days + 7 > current_date
  order by c.start_day desc, c.id desc limit 1;
$$;

grant execute on function public.start_challenge(uuid, uuid, text, int), public.get_challenge(text) to anon, authenticated;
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


-- XP on the leaderboard: total XP, plus what each person earned this week and last week.
alter table public.board add column if not exists xp int not null default 0 check (xp between 0 and 10000000);
alter table public.board add column if not exists xp_wk date;
alter table public.board add column if not exists xp_base int not null default 0;
alter table public.board add column if not exists xp_last int not null default 0;

create or replace function public.set_xp(p_id uuid, p_secret uuid, p_xp int) returns void
language sql security definer set search_path = public as $$
  update board set
    xp_last = case when xp_wk = date_trunc('week', now())::date then xp_last
                   when xp_wk = date_trunc('week', now())::date - 7 then greatest(0, xp - xp_base) else 0 end,
    xp_base = case when xp_wk is null then greatest(0, least(p_xp, 10000000))
                   when xp_wk <> date_trunc('week', now())::date then xp else xp_base end,
    xp_wk = date_trunc('week', now())::date,
    xp = greatest(0, least(p_xp, 10000000))
  where id = p_id and secret = p_secret;
$$;

drop function if exists public.get_board(text);
create function public.get_board(p_group text)
returns table (id uuid, nickname text, habit text, color text, streak int, best int, weekly boolean,
  updated_at timestamptz, last_day date, avatar text, xp int, xp_week int, xp_prev int)
language sql security definer set search_path = public as $$
  select id, nickname, habit, color, streak, best, weekly, updated_at, last_day, avatar, xp,
    case when xp_wk = date_trunc('week', now())::date then greatest(0, xp - xp_base) else 0 end,
    case when xp_wk = date_trunc('week', now())::date then xp_last
         when xp_wk = date_trunc('week', now())::date - 7 then greatest(0, xp - xp_base) else 0 end
  from board where group_code = upper(trim(p_group)) order by streak desc, best desc, updated_at desc limit 100;
$$;

-- Reactions on chat messages.
create table if not exists public.msg_reacts (
  msg_id bigint not null references public.messages(id) on delete cascade,
  from_id uuid not null references public.board(id) on delete cascade,
  emoji text not null check (emoji in ('🔥','👏','😂','❤️','💪')),
  primary key (msg_id, from_id, emoji)
);
alter table public.msg_reacts enable row level security;
revoke all on public.msg_reacts from anon, authenticated;

-- Toggle a reaction on a message in your own group. Returns true if it is now on.
create or replace function public.react_message(p_id uuid, p_secret uuid, p_msg bigint, p_emoji text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from board b join messages m on m.group_code = b.group_code
                 where b.id = p_id and b.secret = p_secret and m.id = p_msg) then return null; end if;
  delete from msg_reacts where msg_id = p_msg and from_id = p_id and emoji = p_emoji;
  if found then return false; end if;
  insert into msg_reacts values (p_msg, p_id, p_emoji);
  return true;
end $$;

drop function if exists public.get_messages(uuid, uuid);
create function public.get_messages(p_id uuid, p_secret uuid)
returns table (id bigint, from_id uuid, nickname text, body text, at timestamptz, reacts jsonb)
language sql security definer set search_path = public as $$
  select m.id, m.from_id, b.nickname, m.body, m.at,
    (select jsonb_object_agg(x.emoji, x.ids) from (select r.emoji, jsonb_agg(r.from_id) ids from msg_reacts r
      where r.msg_id = m.id group by r.emoji) x)
  from messages m join board b on b.id = m.from_id
  where m.group_code = (select x.group_code from board x where x.id = p_id and x.secret = p_secret)
  order by m.id desc limit 80;
$$;

grant execute on function public.set_xp(uuid, uuid, int), public.get_board(text),
  public.react_message(uuid, uuid, bigint, text), public.get_messages(uuid, uuid) to anon, authenticated;
notify pgrst, 'reload schema';

alter table public.messages add column if not exists photo text;
alter table public.messages drop constraint if exists messages_photo_check;
alter table public.messages add constraint messages_photo_check
  check (photo is null or (char_length(photo) <= 160000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$'));
-- A photo message may have no text.
alter table public.messages drop constraint if exists messages_body_check;
alter table public.messages drop constraint if exists messages_body_check2;
alter table public.messages add constraint messages_body_check2
  check (char_length(body) <= 300 and (char_length(body) >= 1 or photo is not null));

-- Send a photo (with an optional caption) to your own group. At most 10 messages a minute and 20 photos an hour per person.
-- Each group keeps its 40 newest photos.
create or replace function public.send_photo(p_id uuid, p_secret uuid, p_photo text, p_body text)
returns bigint language plpgsql security definer set search_path = public as $$
declare g text; n bigint; b text := trim(coalesce(p_body, ''));
begin
  select group_code into g from board where id = p_id and secret = p_secret;
  if g is null or p_photo is null or char_length(b) > 300 then return null; end if;
  if (select count(*) from messages where from_id = p_id and at > now() - interval '1 minute') >= 10 then return null; end if;
  if (select count(*) from messages where from_id = p_id and photo is not null and at > now() - interval '1 hour') >= 20 then return null; end if;
  insert into messages (group_code, from_id, body, photo) values (g, p_id, b, p_photo) returning id into n;
  delete from messages where group_code = g and photo is not null
    and id not in (select m.id from messages m where m.group_code = g and m.photo is not null order by m.id desc limit 40);
  delete from messages where group_code = g and id not in (select m.id from messages m where m.group_code = g order by m.id desc limit 200);
  return n;
end $$;

-- One photo, for members of that group only (the message list only says which messages have one).
create or replace function public.get_photo(p_id uuid, p_secret uuid, p_msg bigint) returns text
language sql security definer set search_path = public as $$
  select m.photo from messages m join board b on b.group_code = m.group_code
  where m.id = p_msg and b.id = p_id and b.secret = p_secret;
$$;

drop function if exists public.get_messages(uuid, uuid);
create function public.get_messages(p_id uuid, p_secret uuid)
returns table (id bigint, from_id uuid, nickname text, body text, at timestamptz, reacts jsonb, has_photo boolean)
language sql security definer set search_path = public as $$
  select m.id, m.from_id, b.nickname, m.body, m.at,
    (select jsonb_object_agg(x.emoji, x.ids) from (select r.emoji, jsonb_agg(r.from_id) ids from msg_reacts r
      where r.msg_id = m.id group by r.emoji) x),
    m.photo is not null
  from messages m join board b on b.id = m.from_id
  where m.group_code = (select x.group_code from board x where x.id = p_id and x.secret = p_secret)
  order by m.id desc limit 80;
$$;

-- Chat alerts say "📷 Photo" for a photo without a caption.
create or replace function public.push_on_message() returns trigger
language plpgsql security definer set search_path = public as $$
declare ids jsonb;
begin
  if exists (select 1 from messages where group_code = new.group_code and id <> new.id and at > now() - interval '1 minute') then return new; end if;
  select jsonb_agg(b.id) into ids from (select id from board where group_code = new.group_code and id <> new.from_id limit 50) b
    where exists (select 1 from push_subs s where s.entry_id = b.id);
  if ids is not null then
    perform push_call(jsonb_build_object('type', 'chat', 'to', ids,
      'text', coalesce(nullif(left(new.body, 120), ''), '📷 Photo'),
      'from', (select nickname from board where id = new.from_id)));
  end if;
  return new;
end $$;

grant execute on function public.send_photo(uuid, uuid, text, text), public.get_photo(uuid, uuid, bigint),
  public.get_messages(uuid, uuid) to anon, authenticated;
notify pgrst, 'reload schema';
