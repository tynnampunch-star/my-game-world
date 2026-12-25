-- MWG_004_FIX_ROOM_RPC_CONFLICT
-- Resolve PL/pgSQL output-column ambiguity in ON CONFLICT targets for room RPCs.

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
