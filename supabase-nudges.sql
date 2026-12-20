-- Update for "done today" on the leaderboard. Paste into Supabase > SQL Editor > New query > Run.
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
