-- MWG_006_LOBBY_TEST_BOTS
alter table public.players add column if not exists is_bot boolean not null default false;

create or replace function private.add_room_bots(p_room_id uuid, p_count integer)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_host_player_id uuid;
  v_count integer;
  v_to_add integer;
  v_seat integer;
  v_i integer;
  v_player_id uuid;
  v_names text[] := array['BOT • MALI','BOT • TONG','BOT • STORM','BOT • EGG','BOT • TEA','BOT • ORANGE','BOT • PIG','BOT • CHAOS','BOT • SPY','BOT • DETECTIVE','BOT • SHADOW','BOT • JOKER'];
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนจัดการบอท' using errcode = '28000'; end if;
  if p_count is null or p_count < 1 or p_count > 12 then raise exception 'จำนวนบอทต้องอยู่ระหว่าง 1–12 ตัว' using errcode = '22023'; end if;
  select gr.* into v_room from public.game_rooms gr where gr.id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'เพิ่มบอทได้เฉพาะห้องที่กำลังรอผู้เล่น' using errcode = '55000'; end if;
  select p.id into v_host_player_id from public.players p where p.auth_user_id = v_uid;
  if v_host_player_id is null or v_host_player_id is distinct from v_room.host_player_id then raise exception 'เฉพาะ Host เท่านั้นที่เพิ่มบอทได้' using errcode = '42501'; end if;
  select count(*), coalesce(max(rp.seat_no),0) into v_count,v_seat from public.room_players rp where rp.room_id=p_room_id and rp.left_at is null;
  v_to_add := least(p_count,v_room.max_players-v_count);
  if v_to_add <= 0 then raise exception 'ห้องเต็มแล้ว ไม่มีที่ว่างสำหรับบอท' using errcode = '54000'; end if;
  for v_i in 1..v_to_add loop
    insert into public.players(nickname,is_bot,last_seen_at) values(v_names[1+((v_i-1)%array_length(v_names,1))],true,now()) returning id into v_player_id;
    insert into public.room_players(room_id,player_id,seat_no,is_ready) values(p_room_id,v_player_id,v_seat+v_i,true);
  end loop;
  return v_to_add;
end;
$$;

create or replace function private.remove_room_bots(p_room_id uuid)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_host_player_id uuid;
  v_removed integer := 0;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนจัดการบอท' using errcode = '28000'; end if;
  select gr.* into v_room from public.game_rooms gr where gr.id=p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'ลบบอทได้เฉพาะห้องที่กำลังรอผู้เล่น' using errcode = '55000'; end if;
  select p.id into v_host_player_id from public.players p where p.auth_user_id=v_uid;
  if v_host_player_id is null or v_host_player_id is distinct from v_room.host_player_id then raise exception 'เฉพาะ Host เท่านั้นที่ลบบอทได้' using errcode = '42501'; end if;
  with removed_members as (
    delete from public.room_players rp using public.players p
    where rp.room_id=p_room_id and rp.left_at is null and p.id=rp.player_id and p.is_bot=true
    returning rp.player_id
  )
  delete from public.players p using removed_members rm where p.id=rm.player_id;
  get diagnostics v_removed = row_count;
  return v_removed;
end;
$$;

create or replace function public.add_room_bots(p_room_id uuid,p_count integer)
returns integer language sql security invoker set search_path=''
as $$ select private.add_room_bots(p_room_id,p_count); $$;

create or replace function public.remove_room_bots(p_room_id uuid)
returns integer language sql security invoker set search_path=''
as $$ select private.remove_room_bots(p_room_id); $$;

revoke all on function private.add_room_bots(uuid,integer) from public,anon;
revoke all on function private.remove_room_bots(uuid) from public,anon;
grant usage on schema private to authenticated;
grant execute on function private.add_room_bots(uuid,integer) to authenticated;
grant execute on function private.remove_room_bots(uuid) to authenticated;
revoke all on function public.add_room_bots(uuid,integer) from public,anon;
revoke all on function public.remove_room_bots(uuid) from public,anon;
grant execute on function public.add_room_bots(uuid,integer) to authenticated;
grant execute on function public.remove_room_bots(uuid) to authenticated;
