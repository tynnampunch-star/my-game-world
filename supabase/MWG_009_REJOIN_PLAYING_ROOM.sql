-- MWG_009_REJOIN_PLAYING_ROOM
-- Existing members may reconnect to rooms in progress or finished games.
-- New members can still join only while a room is waiting.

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

  insert into public.players(nickname, auth_user_id, last_seen_at)
  values (trim(v_profile.nickname), v_uid, now())
  on conflict (auth_user_id) where auth_user_id is not null
  do update set nickname = excluded.nickname, last_seen_at = now()
  returning id into v_player_id;

  -- A participant who is still seated can re-enter a waiting, playing, or finished room.
  if v_room.status in ('waiting','playing','finished') and exists (
    select 1 from public.room_players rp
    where rp.room_id = v_room.id and rp.player_id = v_player_id and rp.left_at is null
  ) then
    return query select v_room.id, v_room.room_code;
    return;
  end if;

  -- Only waiting rooms accept a new participant.
  if v_room.status <> 'waiting' or v_room.expires_at <= now() then
    raise exception 'ห้องนี้เริ่มเกมแล้วหรือปิดรับผู้เล่นใหม่แล้ว' using errcode = '55000';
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
