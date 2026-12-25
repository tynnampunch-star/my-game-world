-- MWG_012_LEGACY_ROOM_COMPATIBILITY
-- Keep this SQL file. Applied to project vkwjazsgkteuyhnlcois.
-- Existing human-hosted rooms remain usable.
-- A machine-owned room cannot be advanced manually by players.

create or replace function private.werewolf_is_host(p_room_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.game_rooms gr
    join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id
      and (
        p.auth_user_id = (select auth.uid())
        or (p.nickname = 'CENTRAL MACHINE' and p.is_bot = true and p.auth_user_id is null)
      )
  );
$$;

create or replace function private.start_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_game public.games%rowtype;
  v_host_user uuid;
  v_is_machine boolean;
  v_count integer;
  v_ready integer;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  select * into v_room from public.game_rooms where id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'ห้องนี้ไม่ได้อยู่ในสถานะรอผู้เล่น' using errcode = '55000'; end if;

  select p.auth_user_id,
         (p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null)
  into v_host_user, v_is_machine
  from public.players p where p.id = v_room.host_player_id;

  if coalesce(v_is_machine, false) then
    if not (select private.is_current_user_in_room(p_room_id)) then
      raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501';
    end if;
  elsif v_host_user is distinct from v_uid then
    raise exception 'เฉพาะ Host เท่านั้นที่เริ่มเกมได้' using errcode = '42501';
  end if;

  select * into v_game from public.games where id = v_room.game_id;
  select count(*), count(*) filter (where is_ready) into v_count, v_ready
  from public.room_players where room_id = p_room_id and left_at is null;
  if v_count < v_game.min_players then raise exception 'ผู้เล่นยังไม่ครบขั้นต่ำของเกมนี้' using errcode = '55000'; end if;
  if v_ready <> v_count then raise exception 'ผู้เล่นทุกคนต้องกดพร้อมก่อนเริ่มเกม' using errcode = '55000'; end if;

  update public.game_rooms set status = 'playing', updated_at = now() where id = p_room_id;
  update public.game_sessions
  set phase = 'setup',
      public_state = jsonb_build_object('stage', 'setup', 'machine_owner', case when v_is_machine then 'central' else 'player' end),
      started_at = now(), updated_at = now(), version = version + 1
  where room_id = p_room_id;

  if v_game.slug = 'werewolf' then perform private.initialize_werewolf_game(p_room_id); end if;
  return true;
end;
$$;

create or replace function private.set_room_ready(p_room_id uuid, p_is_ready boolean)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_player_id uuid;
  v_game_min integer;
  v_count integer;
  v_ready integer;
  v_status text;
  v_is_machine boolean;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501'; end if;

  select id into v_player_id from public.players where auth_user_id = v_uid;
  if v_player_id is null then raise exception 'ไม่พบข้อมูลผู้เล่น' using errcode = 'P0002'; end if;

  update public.room_players rp set is_ready = p_is_ready
  from public.game_rooms gr
  where rp.room_id = p_room_id and rp.player_id = v_player_id and rp.left_at is null
    and gr.id = rp.room_id and gr.status = 'waiting';
  if not found then raise exception 'ไม่สามารถเปลี่ยนสถานะพร้อมได้' using errcode = '55000'; end if;

  select g.min_players, gr.status,
         (p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null)
  into v_game_min, v_status, v_is_machine
  from public.game_rooms gr join public.games g on g.id = gr.game_id
  join public.players p on p.id = gr.host_player_id
  where gr.id = p_room_id;

  select count(*), count(*) filter (where is_ready) into v_count, v_ready
  from public.room_players where room_id = p_room_id and left_at is null;

  if coalesce(v_is_machine, false) and v_status = 'waiting'
     and v_count >= v_game_min and v_ready = v_count then
    perform private.start_game_room(p_room_id);
  end if;
  return true;
end;
$$;

create or replace function public.start_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
begin
  if exists (
    select 1 from public.game_rooms gr join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id and p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null
  ) then
    raise exception 'เครื่องกลางจะเริ่มเกมเองเมื่อผู้เล่นครบและทุกคนกดพร้อม';
  end if;
  return private.start_game_room(p_room_id);
end;
$$;

create or replace function public.resolve_werewolf_night(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
begin
  if exists (
    select 1 from public.game_rooms gr join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id and p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null
  ) then raise exception 'เครื่องกลางจะสรุปกลางคืนให้อัตโนมัติ'; end if;
  return private.resolve_werewolf_night(p_room_id);
end;
$$;

create or replace function public.open_werewolf_voting(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
begin
  if exists (
    select 1 from public.game_rooms gr join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id and p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null
  ) then raise exception 'เครื่องกลางจะเปิดโหวตให้อัตโนมัติ'; end if;
  return private.open_werewolf_voting(p_room_id);
end;
$$;

create or replace function public.resolve_werewolf_vote(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
begin
  if exists (
    select 1 from public.game_rooms gr join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id and p.nickname = 'CENTRAL MACHINE' and p.is_bot and p.auth_user_id is null
  ) then raise exception 'เครื่องกลางจะสรุปผลโหวตให้อัตโนมัติ'; end if;
  return private.resolve_werewolf_vote(p_room_id);
end;
$$;

revoke all on function public.start_game_room(uuid) from public, anon;
revoke all on function public.resolve_werewolf_night(uuid) from public, anon;
revoke all on function public.open_werewolf_voting(uuid) from public, anon;
revoke all on function public.resolve_werewolf_vote(uuid) from public, anon;
grant execute on function public.start_game_room(uuid) to authenticated;
grant execute on function public.resolve_werewolf_night(uuid) to authenticated;
grant execute on function public.open_werewolf_voting(uuid) to authenticated;
grant execute on function public.resolve_werewolf_vote(uuid) to authenticated;
