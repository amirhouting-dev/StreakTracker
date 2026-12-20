-- Group streak + photo check-ins. Paste into Supabase > SQL Editor > New query > Run.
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
