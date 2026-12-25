-- MWG_016_WEREWOLF_SETTINGS_AND_PHASE_INFO.sql
-- Adds an optional room-level wolf-count setting, exposes phase start time
-- for a visible countdown, and restores playful bodyguard announcements.
-- Existing two-argument create_game_room remains compatible.

create or replace function private.create_game_room(
  p_game_slug text,
  p_max_players integer,
  p_wolf_count integer
)
returns table(room_id uuid, room_code text)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_game public.games%rowtype;
  v_machine_id uuid;
  v_room_id uuid;
  v_code text;
  v_try integer := 0;
  v_max_wolves integer;
  v_wolves integer;
begin
  if v_uid is null then
    raise exception 'กรุณาเข้าสู่ระบบก่อนสร้างห้อง' using errcode = '28000';
  end if;
  select * into v_profile from public.profiles where id = v_uid;
  if not found or length(trim(coalesce(v_profile.nickname, ''))) = 0 or v_profile.nickname = 'PLAYER' then
    raise exception 'กรุณาตั้งชื่อสมาชิกก่อนสร้างห้อง' using errcode = '23514';
  end if;
  select * into v_game from public.games where slug = lower(trim(p_game_slug)) and status = 'published';
  if not found then raise exception 'ไม่พบเกมนี้หรือเกมยังไม่เปิดให้บริการ' using errcode = 'P0002'; end if;

  if v_game.slug = 'werewolf' then
    if p_max_players < 5 or p_max_players > 12 then
      raise exception 'WEREWOLF รองรับผู้เล่น 5–12 คน' using errcode = '22023';
    end if;
    v_max_wolves := case when p_max_players >= 10 then 3 when p_max_players >= 7 then 2 else 1 end;
    v_wolves := coalesce(p_wolf_count, v_max_wolves);
    if v_wolves < 1 or v_wolves > v_max_wolves then
      raise exception 'จำนวนหมาป่าไม่เหมาะกับจำนวนผู้เล่นในห้อง' using errcode = '22023';
    end if;
  elsif v_game.slug = 'cs-files' then
    if p_max_players <> 4 then raise exception 'C.S. FILES กำหนดผู้เล่น 4 คน' using errcode = '22023'; end if;
    v_wolves := null;
  elsif p_max_players < v_game.min_players or p_max_players > v_game.max_players then
    raise exception 'จำนวนผู้เล่นไม่อยู่ในช่วงที่เกมกำหนด' using errcode = '22023';
    v_wolves := null;
  end if;

  insert into public.players(nickname, is_bot, last_seen_at)
  values ('CENTRAL MACHINE', true, now())
  on conflict do nothing;
  select id into v_machine_id from public.players
  where nickname = 'CENTRAL MACHINE' and is_bot = true and auth_user_id is null limit 1;
  if v_machine_id is null then raise exception 'ไม่สามารถเตรียมเครื่องกลางได้' using errcode = 'P0001'; end if;

  loop
    v_try := v_try + 1;
    if v_try > 10 then raise exception 'ไม่สามารถสร้างรหัสห้องได้ กรุณาลองอีกครั้ง'; end if;
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    insert into public.game_rooms(game_id, room_code, host_player_id, max_players, settings, created_by)
    values (v_game.id, v_code, v_machine_id, p_max_players,
      jsonb_build_object('game_slug', v_game.slug, 'central_machine', true, 'wolf_count', v_wolves), v_uid)
    on conflict on constraint game_rooms_room_code_key do nothing
    returning id into v_room_id;
    exit when v_room_id is not null;
  end loop;

  insert into public.game_sessions(room_id, game_id, phase, public_state)
  values (v_room_id, v_game.id, 'lobby',
    jsonb_build_object('stage', 'lobby', 'machine_owner', 'central', 'wolf_count', v_wolves));
  return query select v_room_id, v_code;
end;
$function$;

create or replace function public.create_game_room(p_game_slug text, p_max_players integer, p_wolf_count integer)
returns table(room_id uuid, room_code text)
language sql
security definer
set search_path = ''
as $function$
  select * from private.create_game_room(p_game_slug, p_max_players, p_wolf_count);
$function$;

revoke all on function private.create_game_room(text, integer, integer) from public, anon;
grant execute on function private.create_game_room(text, integer, integer) to authenticated;
revoke all on function public.create_game_room(text, integer, integer) from public, anon;
grant execute on function public.create_game_room(text, integer, integer) to authenticated;

create or replace function private.initialize_werewolf_game(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare v_count integer; v_max_wolves integer; v_wolves integer; v_player record; v_role text; v_index integer := 0;
begin
  delete from private.werewolf_actions where room_id=p_room_id;
  delete from private.werewolf_roles where room_id=p_room_id;
  delete from public.werewolf_player_public where room_id=p_room_id;
  select count(*) into v_count from public.room_players rp where rp.room_id=p_room_id and rp.left_at is null;
  if v_count < 5 or v_count > 12 then raise exception 'WEREWOLF ต้องมีผู้เล่น 5–12 คน' using errcode='22023'; end if;
  v_max_wolves := case when v_count>=10 then 3 when v_count>=7 then 2 else 1 end;
  select coalesce(nullif(gr.settings->>'wolf_count','')::integer, v_max_wolves) into v_wolves
  from public.game_rooms gr where gr.id=p_room_id;
  if v_wolves < 1 or v_wolves > v_max_wolves then raise exception 'จำนวนหมาป่าไม่เหมาะกับจำนวนผู้เล่นในห้อง' using errcode='22023'; end if;
  for v_player in select rp.player_id,rp.seat_no from public.room_players rp where rp.room_id=p_room_id and rp.left_at is null order by random()
  loop
    v_index := v_index + 1;
    if v_index <= v_wolves then v_role := 'werewolf';
    elsif v_index = v_wolves+1 then v_role := 'seer';
    elsif v_index = v_wolves+2 then v_role := 'bodyguard';
    elsif v_index = v_wolves+3 then v_role := 'witch';
    else v_role := 'villager'; end if;
    insert into private.werewolf_roles(room_id,player_id,role,team)
    values(p_room_id,v_player.player_id,v_role,case when v_role='werewolf' then 'werewolf' else 'village' end);
    insert into public.werewolf_player_public(room_id,player_id,is_alive,is_injured)
    values(p_room_id,v_player.player_id,true,false);
  end loop;
  update public.game_sessions
  set phase='night', public_state=jsonb_build_object('stage','night','day_number',1,
    'announcement','ทุกคนหลับตา... คืนแรกเริ่มขึ้นแล้ว','framed_player_id',null,'winner',null,
    'penalties','[]'::jsonb,'wolf_count',v_wolves), updated_at=now(),version=version+1
  where room_id=p_room_id;
end;
$function$;

create or replace function private.get_werewolf_state(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare v_player_id uuid; v_result jsonb;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode='42501'; end if;
  select private.werewolf_player_id(p_room_id) into v_player_id;
  select jsonb_build_object(
    'phase',gs.phase,'phase_updated_at',gs.updated_at,'public_state',gs.public_state,
    'players',coalesce((
      select jsonb_agg(jsonb_build_object('player_id',p.id,'nickname',p.nickname,'seat_no',rp.seat_no,
        'is_bot',p.is_bot,'is_alive',wpp.is_alive,'is_injured',wpp.is_injured,
        'is_me',(p.id=v_player_id),'is_host',(p.id=gr.host_player_id)) order by rp.seat_no)
      from public.room_players rp join public.players p on p.id=rp.player_id
      join public.werewolf_player_public wpp on wpp.room_id=rp.room_id and wpp.player_id=rp.player_id
      where rp.room_id=p_room_id and rp.left_at is null
    ),'[]'::jsonb),
    'votes_cast',(select count(*) from private.werewolf_actions wa where wa.room_id=p_room_id
      and wa.day_number=coalesce((gs.public_state->>'day_number')::int,1) and wa.phase='vote')
  ) into v_result
  from public.game_sessions gs join public.game_rooms gr on gr.id=gs.room_id
  where gs.room_id=p_room_id;
  return v_result;
end;
$function$;

do $function$
declare v_def text;
begin
  v_def := pg_get_functiondef('private.resolve_werewolf_night(uuid)'::regprocedure);
  v_def := replace(v_def, 'บอดี้การ์ดโดนทำร้ายสาหัส แต่ยังรอดจากการโจมตีครั้งแรก! ',
    'บอดี้การ์ดโดนจัดหนักจนเกราะแทบหลุด... แต่ยังรอดจากการโจมตีแรกแบบเฉียดฉิว! ');
  v_def := replace(v_def, 'บอดี้การ์ดโดนทำร้ายสาหัสขณะปกป้องเพื่อน แต่ช่วยชีวิตเป้าหมายไว้ได้! ',
    'บอดี้การ์ดพุ่งรับกรงเล็บแทนเพื่อนจนเกราะร้าวยับ! แต่เป้าหมายรอดปลอดภัย! ');
  execute v_def;
end;
$function$;
