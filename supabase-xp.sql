-- XP race + chat reactions. Paste into Supabase > SQL Editor > New query > Run. Safe to run again.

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
