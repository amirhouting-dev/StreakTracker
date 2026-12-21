-- Group chat. Paste into Supabase > SQL Editor > New query > Run.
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
