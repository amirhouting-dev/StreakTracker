-- Reactions on the leaderboard (🔥 💪 👏). Paste into Supabase > SQL Editor > New query > Run.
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
