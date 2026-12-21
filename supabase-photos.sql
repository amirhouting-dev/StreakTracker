-- Photos in group chat. Paste into Supabase > SQL Editor > New query > Run. Safe to run again.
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
