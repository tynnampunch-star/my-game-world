-- MWG_003_ROOM_LOBBY_SYSTEM
-- Keep this SQL file. Applied to project vkwjazsgkteuyhnlcois.
-- Builds the authenticated room / invitation / waiting-lobby layer on top of MWG_001 and MWG_002.

alter table public.players
  add column if not exists auth_user_id uuid references auth.users(id) on delete cascade;

create unique index if not exists players_auth_user_id_uidx
  on public.players(auth_user_id) where auth_user_id is not null;

create unique index if not exists room_players_room_player_uidx
  on public.room_players(room_id, player_id);

create index if not exists room_players_active_room_idx
  on public.room_players(room_id, left_at, seat_no);

create schema if not exists private;

create or replace function private.is_current_user_in_room(p_room_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.room_players rp
    join public.players p on p.id = rp.player_id
    where rp.room_id = p_room_id and rp.left_at is null
      and p.auth_user_id = (select auth.uid())
  );
$$;

create or replace function private.can_view_player(p_player_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from public.room_players target_rp
    join public.room_players my_rp
      on my_rp.room_id = target_rp.room_id and my_rp.left_at is null
    join public.players my_player on my_player.id = my_rp.player_id
    where target_rp.player_id = p_player_id and target_rp.left_at is null
      and my_player.auth_user_id = (select auth.uid())
  );
$$;

create or replace function private.create_game_room(p_game_slug text, p_max_players integer)
returns table(room_id uuid, room_code text)
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_game public.games%rowtype;
  v_player_id uuid;
  v_room_id uuid;
  v_code text;
  v_try integer := 0;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนสร้างห้อง' using errcode = '28000'; end if;
  select * into v_profile from public.profiles where id = v_uid;
  if not found or length(trim(coalesce(v_profile.nickname, ''))) = 0 or v_profile.nickname = 'PLAYER' then
    raise exception 'กรุณาตั้งชื่อผู้เล่นก่อนสร้างห้อง' using errcode = '23514';
  end if;

  select * into v_game from public.games
  where slug = lower(trim(p_game_slug)) and status = 'published';
  if not found then raise exception 'ไม่พบเกมนี้หรือเกมยังไม่เปิดให้บริการ' using errcode = 'P0002'; end if;

  if v_game.slug = 'werewolf' then
    if p_max_players < 5 or p_max_players > 12 then raise exception 'WEREWOLF รองรับผู้เล่น 5–12 คน' using errcode = '22023'; end if;
  elsif v_game.slug = 'cs-files' then
    if p_max_players <> 4 then raise exception 'C.S. FILES กำหนดผู้เล่น 4 คน' using errcode = '22023'; end if;
  elsif p_max_players < v_game.min_players or p_max_players > v_game.max_players then
    raise exception 'จำนวนผู้เล่นไม่อยู่ในช่วงที่เกมกำหนด' using errcode = '22023';
  end if;

  insert into public.players(nickname, auth_user_id, last_seen_at)
  values (trim(v_profile.nickname), v_uid, now())
  on conflict (auth_user_id) where auth_user_id is not null
  do update set nickname = excluded.nickname, last_seen_at = now()
  returning id into v_player_id;

  loop
    v_try := v_try + 1;
    if v_try > 10 then raise exception 'ไม่สามารถสร้างรหัสห้องได้ กรุณาลองอีกครั้ง'; end if;
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    insert into public.game_rooms(game_id, room_code, host_player_id, max_players, settings)
    values (v_game.id, v_code, v_player_id, p_max_players, jsonb_build_object('game_slug', v_game.slug))
    on conflict on constraint game_rooms_room_code_key do nothing
    returning id into v_room_id;
    exit when v_room_id is not null;
  end loop;

  insert into public.room_players(room_id, player_id, seat_no, is_ready)
  values (v_room_id, v_player_id, 1, true);
  insert into public.game_sessions(room_id, game_id, phase, public_state)
  values (v_room_id, v_game.id, 'lobby', jsonb_build_object('stage', 'lobby'));
  return query select v_room_id, v_code;
end;
$$;

create or replace function private.join_game_room(p_room_code text)
returns table(room_id uuid, room_code text)
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_player_id uuid;
  v_room public.game_rooms%rowtype;
  v_count integer;
  v_seat integer;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนเข้าห้อง' using errcode = '28000'; end if;
  select * into v_profile from public.profiles where id = v_uid;
  if not found or length(trim(coalesce(v_profile.nickname, ''))) = 0 or v_profile.nickname = 'PLAYER' then
    raise exception 'กรุณาตั้งชื่อผู้เล่นก่อนเข้าห้อง' using errcode = '23514';
  end if;

  select gr.* into v_room from public.game_rooms gr
  where gr.room_code = upper(trim(p_room_code)) for update;
  if not found then raise exception 'ไม่พบรหัสห้องนี้ กรุณาตรวจสอบอีกครั้ง' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' or v_room.expires_at <= now() then
    raise exception 'ห้องนี้ปิดแล้วหรือเริ่มเกมไปแล้ว' using errcode = '55000';
  end if;

  insert into public.players(nickname, auth_user_id, last_seen_at)
  values (trim(v_profile.nickname), v_uid, now())
  on conflict (auth_user_id) where auth_user_id is not null
  do update set nickname = excluded.nickname, last_seen_at = now()
  returning id into v_player_id;

  if exists (select 1 from public.room_players rp where rp.room_id = v_room.id and rp.player_id = v_player_id and rp.left_at is null) then
    return query select v_room.id, v_room.room_code;
    return;
  end if;

  select count(*) into v_count from public.room_players rp where rp.room_id = v_room.id and rp.left_at is null;
  if v_count >= v_room.max_players then raise exception 'ห้องนี้เต็มแล้ว' using errcode = '54000'; end if;
  select coalesce(max(rp.seat_no), 0) + 1 into v_seat from public.room_players rp where rp.room_id = v_room.id;

  insert into public.room_players(room_id, player_id, seat_no, is_ready, left_at)
  values (v_room.id, v_player_id, v_seat, false, null)
  on conflict on constraint room_players_room_id_player_id_key
  do update set seat_no = excluded.seat_no, is_ready = false, left_at = null, joined_at = now();

  return query select v_room.id, v_room.room_code;
end;
$$;

create or replace function private.set_room_ready(p_room_id uuid, p_is_ready boolean)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_player_id uuid;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  select id into v_player_id from public.players where auth_user_id = v_uid;
  if v_player_id is null then raise exception 'ไม่พบข้อมูลผู้เล่น' using errcode = 'P0002'; end if;
  update public.room_players rp set is_ready = p_is_ready
  from public.game_rooms gr
  where rp.room_id = p_room_id and rp.player_id = v_player_id and rp.left_at is null
    and gr.id = rp.room_id and gr.status = 'waiting';
  if not found then raise exception 'ไม่สามารถเปลี่ยนสถานะพร้อมได้' using errcode = '55000'; end if;
  return true;
end;
$$;

create or replace function private.start_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_game public.games%rowtype;
  v_host_user uuid;
  v_count integer;
  v_ready integer;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  select * into v_room from public.game_rooms where id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'ห้องนี้ไม่ได้อยู่ในสถานะรอผู้เล่น' using errcode = '55000'; end if;
  select auth_user_id into v_host_user from public.players where id = v_room.host_player_id;
  if v_host_user is distinct from v_uid then raise exception 'เฉพาะ Host เท่านั้นที่เริ่มเกมได้' using errcode = '42501'; end if;

  select * into v_game from public.games where id = v_room.game_id;
  select count(*), count(*) filter (where is_ready) into v_count, v_ready
  from public.room_players where room_id = p_room_id and left_at is null;
  if v_count < v_game.min_players then raise exception 'ผู้เล่นยังไม่ครบขั้นต่ำของเกมนี้' using errcode = '55000'; end if;
  if v_ready <> v_count then raise exception 'ผู้เล่นทุกคนต้องกดพร้อมก่อนเริ่มเกม' using errcode = '55000'; end if;

  update public.game_rooms set status = 'playing', updated_at = now() where id = p_room_id;
  update public.game_sessions
  set phase = 'setup', public_state = jsonb_build_object('stage', 'setup'),
      started_at = now(), updated_at = now(), version = version + 1
  where room_id = p_room_id;
  return true;
end;
$$;

create or replace function private.leave_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_player_id uuid; v_host_id uuid; v_status text;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  select id into v_player_id from public.players where auth_user_id = v_uid;
  if v_player_id is null then return true; end if;
  select host_player_id, status into v_host_id, v_status from public.game_rooms where id = p_room_id for update;
  if not found then return true; end if;

  if v_host_id = v_player_id and v_status = 'waiting' then
    update public.game_rooms set status = 'closed', updated_at = now() where id = p_room_id;
    update public.room_players set left_at = now() where room_id = p_room_id and left_at is null;
  else
    update public.room_players set left_at = now()
    where room_id = p_room_id and player_id = v_player_id and left_at is null;
  end if;
  return true;
end;
$$;

create or replace function public.create_game_room(p_game_slug text, p_max_players integer)
returns table(room_id uuid, room_code text)
language sql security invoker set search_path = ''
as $$ select * from private.create_game_room(p_game_slug, p_max_players); $$;

create or replace function public.join_game_room(p_room_code text)
returns table(room_id uuid, room_code text)
language sql security invoker set search_path = ''
as $$ select * from private.join_game_room(p_room_code); $$;

create or replace function public.set_room_ready(p_room_id uuid, p_is_ready boolean)
returns boolean
language sql security invoker set search_path = ''
as $$ select private.set_room_ready(p_room_id, p_is_ready); $$;

create or replace function public.start_game_room(p_room_id uuid)
returns boolean
language sql security invoker set search_path = ''
as $$ select private.start_game_room(p_room_id); $$;

create or replace function public.leave_game_room(p_room_id uuid)
returns boolean
language sql security invoker set search_path = ''
as $$ select private.leave_game_room(p_room_id); $$;

revoke all on function private.is_current_user_in_room(uuid) from public, anon;
revoke all on function private.can_view_player(uuid) from public, anon;
revoke all on function private.create_game_room(text, integer) from public, anon;
revoke all on function private.join_game_room(text) from public, anon;
revoke all on function private.set_room_ready(uuid, boolean) from public, anon;
revoke all on function private.start_game_room(uuid) from public, anon;
revoke all on function private.leave_game_room(uuid) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.is_current_user_in_room(uuid) to authenticated;
grant execute on function private.can_view_player(uuid) to authenticated;
grant execute on function private.create_game_room(text, integer) to authenticated;
grant execute on function private.join_game_room(text) to authenticated;
grant execute on function private.set_room_ready(uuid, boolean) to authenticated;
grant execute on function private.start_game_room(uuid) to authenticated;
grant execute on function private.leave_game_room(uuid) to authenticated;

revoke all on function public.create_game_room(text, integer) from public, anon;
revoke all on function public.join_game_room(text) from public, anon;
revoke all on function public.set_room_ready(uuid, boolean) from public, anon;
revoke all on function public.start_game_room(uuid) from public, anon;
revoke all on function public.leave_game_room(uuid) from public, anon;
grant execute on function public.create_game_room(text, integer) to authenticated;
grant execute on function public.join_game_room(text) to authenticated;
grant execute on function public.set_room_ready(uuid, boolean) to authenticated;
grant execute on function public.start_game_room(uuid) to authenticated;
grant execute on function public.leave_game_room(uuid) to authenticated;

grant select on public.players, public.game_rooms, public.room_players, public.game_sessions to authenticated;

drop policy if exists "Members can view players in their rooms" on public.players;
create policy "Members can view players in their rooms" on public.players
for select to authenticated
using (auth_user_id = (select auth.uid()) or (select private.can_view_player(id)));

drop policy if exists "Members can view their active rooms" on public.game_rooms;
create policy "Members can view their active rooms" on public.game_rooms
for select to authenticated
using ((select private.is_current_user_in_room(id)));

drop policy if exists "Members can view players in active rooms" on public.room_players;
create policy "Members can view players in active rooms" on public.room_players
for select to authenticated
using ((select private.is_current_user_in_room(room_id)));

drop policy if exists "Members can view sessions in active rooms" on public.game_sessions;
create policy "Members can view sessions in active rooms" on public.game_sessions
for select to authenticated
using ((select private.is_current_user_in_room(room_id)));

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='game_rooms') then
    alter publication supabase_realtime add table public.game_rooms;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='room_players') then
    alter publication supabase_realtime add table public.room_players;
  end if;
end;
$$;
