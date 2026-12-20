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
