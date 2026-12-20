-- Group challenges. Paste into Supabase > SQL Editor > New query > Run.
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
