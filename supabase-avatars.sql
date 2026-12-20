-- Profile pictures on the leaderboard. Paste into Supabase > SQL Editor > New query > Run.
-- Pictures are shrunk on the phone to a small square JPEG before upload (a few KB).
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
