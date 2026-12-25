
-- MWG_007_WEREWOLF_GAMEPLAY
-- Private roles and actions. Public state never contains another player's role.
create table if not exists private.werewolf_roles (
  room_id uuid not null references public.game_rooms(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  role text not null check (role in ('werewolf','seer','bodyguard','witch','villager')),
  team text not null check (team in ('werewolf','village')),
  is_alive boolean not null default true,
  is_injured boolean not null default false,
  first_attack_survived boolean not null default false,
  witch_heal_used boolean not null default false,
  witch_poison_used boolean not null default false,
  created_at timestamptz not null default now(),
  primary key(room_id,player_id)
);
alter table private.werewolf_roles enable row level security;
revoke all on table private.werewolf_roles from public, anon, authenticated;

create table if not exists private.werewolf_actions (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.game_rooms(id) on delete cascade,
  day_number integer not null,
  phase text not null check (phase in ('night','vote')),
  actor_player_id uuid not null references public.players(id) on delete cascade,
  action_type text not null,
  target_player_id uuid references public.players(id) on delete set null,
  secondary_target_player_id uuid references public.players(id) on delete set null,
  result_private jsonb,
  created_at timestamptz not null default now(),
  unique(room_id,day_number,phase,actor_player_id)
);
alter table private.werewolf_actions enable row level security;
revoke all on table private.werewolf_actions from public, anon, authenticated;

create table if not exists public.werewolf_player_public (
  room_id uuid not null references public.game_rooms(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  is_alive boolean not null default true,
  is_injured boolean not null default false,
  primary key(room_id,player_id)
);
alter table public.werewolf_player_public enable row level security;
revoke all on table public.werewolf_player_public from public, anon;
grant select on public.werewolf_player_public to authenticated;
drop policy if exists "Room members can view werewolf public status" on public.werewolf_player_public;
create policy "Room members can view werewolf public status"
on public.werewolf_player_public for select to authenticated
using ((select private.is_current_user_in_room(room_id)));

create or replace function private.werewolf_is_host(p_room_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
   select 1 from public.game_rooms gr
   join public.players p on p.id=gr.host_player_id
   where gr.id=p_room_id and p.auth_user_id=(select auth.uid())
 );
$$;

create or replace function private.werewolf_player_id(p_room_id uuid)
returns uuid language sql stable security definer set search_path=''
as $$
 select p.id from public.players p
 join public.room_players rp on rp.player_id=p.id
 where rp.room_id=p_room_id and rp.left_at is null
   and p.auth_user_id=(select auth.uid())
 limit 1;
$$;

create or replace function private.finish_werewolf_game(p_room_id uuid,p_winner text,p_summary text)
returns void language plpgsql security definer set search_path=''
as $$
declare
  v_penalties jsonb;
begin
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'player_id',p.id,
      'nickname',p.nickname,
      'penalty',(array[
        'พูดเหมือนผู้ประกาศข่าว 20 วินาที',
        'ทำเสียงสัตว์ให้เพื่อนทาย',
        'พูดชมคนทางซ้าย 3 อย่าง',
        'เล่าเรื่องน่าอายแบบไม่เอ่ยชื่อ',
        'ทำหน้าตกใจค้าง 10 วินาที',
        'พูดประโยคถัดไปเป็นเสียงหุ่นยนต์',
        'ตั้งฉายาให้ตัวเองหนึ่งชื่อ',
        'ทำท่าดีใจเหมือนได้แชมป์'
      ])[1+floor(random()*8)::int]
    )
  ),'[]'::jsonb)
  into v_penalties
  from private.werewolf_roles wr
  join public.players p on p.id=wr.player_id
  where wr.room_id=p_room_id
    and ((p_winner='village' and wr.team='werewolf') or (p_winner='werewolf' and wr.team='village'));

  update public.game_sessions
  set phase='ended',
      public_state=coalesce(public_state,'{}'::jsonb)||jsonb_build_object(
        'stage','ended','winner',p_winner,'announcement',p_summary,
        'penalties',v_penalties
      ),
      finished_at=now(),updated_at=now(),version=version+1
  where room_id=p_room_id;

  update public.game_rooms set status='finished',updated_at=now() where id=p_room_id;
end;
$$;

create or replace function private.initialize_werewolf_game(p_room_id uuid)
returns void language plpgsql security definer set search_path=''
as $$
declare
  v_count integer;
  v_wolves integer;
  v_player record;
  v_role text;
  v_index integer := 0;
  v_wolf_index integer := 0;
begin
  delete from private.werewolf_actions where room_id=p_room_id;
  delete from private.werewolf_roles where room_id=p_room_id;
  delete from public.werewolf_player_public where room_id=p_room_id;

  select count(*) into v_count
  from public.room_players rp
  where rp.room_id=p_room_id and rp.left_at is null;
  if v_count < 5 or v_count > 12 then
    raise exception 'WEREWOLF ต้องมีผู้เล่น 5–12 คน' using errcode='22023';
  end if;

  v_wolves := case when v_count>=10 then 3 when v_count>=7 then 2 else 1 end;

  for v_player in
    select rp.player_id,rp.seat_no
    from public.room_players rp
    where rp.room_id=p_room_id and rp.left_at is null
    order by random()
  loop
    v_index := v_index + 1;
    if v_index <= v_wolves then
      v_role := 'werewolf'; v_wolf_index := v_wolf_index + 1;
    elsif v_index = v_wolves+1 then v_role := 'seer';
    elsif v_index = v_wolves+2 then v_role := 'bodyguard';
    elsif v_index = v_wolves+3 then v_role := 'witch';
    else v_role := 'villager';
    end if;

    insert into private.werewolf_roles(room_id,player_id,role,team)
    values(p_room_id,v_player.player_id,v_role,case when v_role='werewolf' then 'werewolf' else 'village' end);

    insert into public.werewolf_player_public(room_id,player_id,is_alive,is_injured)
    values(p_room_id,v_player.player_id,true,false);
  end loop;

  update public.game_sessions
  set phase='night',
      public_state=jsonb_build_object(
        'stage','night','day_number',1,
        'announcement','ทุกคนหลับตา... คืนแรกเริ่มขึ้นแล้ว',
        'framed_player_id',null,'winner',null,'penalties','[]'::jsonb,
        'wolf_count',v_wolves
      ),
      updated_at=now(),version=version+1
  where room_id=p_room_id;
end;
$$;

-- Start function replacement: preserve all existing lobby validations and initialize werewolf roles transactionally.
create or replace function private.start_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_game public.games%rowtype;
  v_host_user uuid;
  v_count integer;
  v_ready integer;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  select * into v_room from public.game_rooms where id=p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode='P0002'; end if;
  if v_room.status<>'waiting' then raise exception 'ห้องนี้ไม่ได้อยู่ในสถานะรอผู้เล่น' using errcode='55000'; end if;
  select auth_user_id into v_host_user from public.players where id=v_room.host_player_id;
  if v_host_user is distinct from v_uid then raise exception 'เฉพาะ Host เท่านั้นที่เริ่มเกมได้' using errcode='42501'; end if;
  select * into v_game from public.games where id=v_room.game_id;
  select count(*),count(*) filter(where is_ready) into v_count,v_ready
  from public.room_players where room_id=p_room_id and left_at is null;
  if v_count<v_game.min_players then raise exception 'ผู้เล่นยังไม่ครบขั้นต่ำของเกมนี้' using errcode='55000'; end if;
  if v_ready<>v_count then raise exception 'ผู้เล่นทุกคนต้องกดพร้อมก่อนเริ่มเกม' using errcode='55000'; end if;

  update public.game_rooms set status='playing',updated_at=now() where id=p_room_id;
  update public.game_sessions
  set phase='setup',public_state=jsonb_build_object('stage','setup'),
      started_at=now(),updated_at=now(),version=version+1
  where room_id=p_room_id;

  if v_game.slug='werewolf' then
    perform private.initialize_werewolf_game(p_room_id);
  end if;
  return true;
end;
$$;

create or replace function private.get_werewolf_state(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_player_id uuid; v_result jsonb;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode='42501'; end if;
  select private.werewolf_player_id(p_room_id) into v_player_id;
  select jsonb_build_object(
    'phase',gs.phase,
    'public_state',gs.public_state,
    'players',coalesce((
      select jsonb_agg(jsonb_build_object(
        'player_id',p.id,'nickname',p.nickname,'seat_no',rp.seat_no,
        'is_bot',p.is_bot,'is_alive',wpp.is_alive,'is_injured',wpp.is_injured,
        'is_me',(p.id=v_player_id),'is_host',(p.id=gr.host_player_id)
      ) order by rp.seat_no)
      from public.room_players rp
      join public.players p on p.id=rp.player_id
      join public.werewolf_player_public wpp on wpp.room_id=rp.room_id and wpp.player_id=rp.player_id
      where rp.room_id=p_room_id and rp.left_at is null
    ),'[]'::jsonb),
    'votes_cast',(
      select count(*) from private.werewolf_actions wa
      where wa.room_id=p_room_id and wa.day_number=coalesce((gs.public_state->>'day_number')::int,1)
        and wa.phase='vote'
    )
  ) into v_result
  from public.game_sessions gs
  join public.game_rooms gr on gr.id=gs.room_id
  where gs.room_id=p_room_id;
  return v_result;
end;
$$;

create or replace function private.get_my_werewolf_role(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_player_id uuid;
  v_role record;
  v_leader uuid;
  v_result jsonb;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode='42501'; end if;
  v_player_id:=private.werewolf_player_id(p_room_id);
  select * into v_role from private.werewolf_roles
  where room_id=p_room_id and player_id=v_player_id;
  if not found then raise exception 'ยังไม่มีบทบาทสำหรับห้องนี้' using errcode='P0002'; end if;

  select wr.player_id into v_leader
  from private.werewolf_roles wr
  join public.room_players rp on rp.room_id=wr.room_id and rp.player_id=wr.player_id
  where wr.room_id=p_room_id and wr.role='werewolf' and wr.is_alive and rp.left_at is null
  order by rp.seat_no limit 1;

  select jsonb_build_object(
    'role',v_role.role,'team',v_role.team,
    'is_alive',v_role.is_alive,'is_injured',v_role.is_injured,
    'is_wolf_leader',(v_role.role='werewolf' and v_player_id=v_leader),
    'witch_heal_used',v_role.witch_heal_used,
    'witch_poison_used',v_role.witch_poison_used,
    'seer_result',(
      select wa.result_private from private.werewolf_actions wa
      where wa.room_id=p_room_id and wa.actor_player_id=v_player_id
        and wa.action_type='seer_scan'
      order by wa.day_number desc limit 1
    ),
    'night_action',(
      select jsonb_build_object('action_type',wa.action_type,'target_player_id',wa.target_player_id,'secondary_target_player_id',wa.secondary_target_player_id)
      from private.werewolf_actions wa
      where wa.room_id=p_room_id and wa.actor_player_id=v_player_id and wa.phase='night'
        and wa.day_number=(select (gs.public_state->>'day_number')::int from public.game_sessions gs where gs.room_id=p_room_id)
      limit 1
    ),
    'vote_action',(
      select jsonb_build_object('action_type',wa.action_type,'target_player_id',wa.target_player_id)
      from private.werewolf_actions wa
      where wa.room_id=p_room_id and wa.actor_player_id=v_player_id and wa.phase='vote'
        and wa.day_number=(select (gs.public_state->>'day_number')::int from public.game_sessions gs where gs.room_id=p_room_id)
      limit 1
    ),
    'wolf_teammates',case when v_role.role='werewolf' then (
      select coalesce(jsonb_agg(p.nickname),'[]'::jsonb)
      from private.werewolf_roles wr
      join public.players p on p.id=wr.player_id
      where wr.room_id=p_room_id and wr.role='werewolf' and wr.player_id<>v_player_id and wr.is_alive
    ) else '[]'::jsonb end
  ) into v_result;
  return v_result;
end;
$$;

create or replace function private.submit_werewolf_night_action(
  p_room_id uuid,p_action_type text,p_target_player_id uuid default null,p_secondary_target_player_id uuid default null
)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_player_id uuid;
  v_role private.werewolf_roles%rowtype;
  v_phase text;
  v_day integer;
  v_target_alive boolean;
  v_second_alive boolean;
  v_leader uuid;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode='42501'; end if;
  v_player_id:=private.werewolf_player_id(p_room_id);
  select phase,(public_state->>'day_number')::int into v_phase,v_day from public.game_sessions where room_id=p_room_id;
  if v_phase<>'night' then raise exception 'ตอนนี้ไม่ใช่ช่วงกลางคืน' using errcode='55000'; end if;
  select * into v_role from private.werewolf_roles where room_id=p_room_id and player_id=v_player_id;
  if not found or not v_role.is_alive then raise exception 'ผู้เล่นที่ตายแล้วไม่สามารถใช้ความสามารถได้' using errcode='42501'; end if;

  if p_action_type in ('wolf_attack','wolf_frame') then
    if v_role.role<>'werewolf' then raise exception 'บทบาทของคุณไม่สามารถใช้คำสั่งหมาป่าได้' using errcode='42501'; end if;
    select wr.player_id into v_leader
    from private.werewolf_roles wr join public.room_players rp on rp.room_id=wr.room_id and rp.player_id=wr.player_id
    where wr.room_id=p_room_id and wr.role='werewolf' and wr.is_alive and rp.left_at is null
    order by rp.seat_no limit 1;
    if v_player_id is distinct from v_leader then raise exception 'คืนนี้ตัวแทนหมาป่าเป็นผู้เลือกการกระทำ' using errcode='42501'; end if;
    if p_target_player_id is null or p_target_player_id=v_player_id then raise exception 'กรุณาเลือกเป้าหมายที่ถูกต้อง' using errcode='22023'; end if;
    if exists(select 1 from private.werewolf_roles wr where wr.room_id=p_room_id and wr.player_id=p_target_player_id and wr.team='werewolf') then
      raise exception 'หมาป่าไม่สามารถเลือกพวกเดียวกันเป็นเป้าหมายได้' using errcode='22023';
    end if;
  elsif p_action_type='seer_scan' then
    if v_role.role<>'seer' then raise exception 'คุณไม่ใช่ผู้ทำนาย' using errcode='42501'; end if;
    if p_target_player_id is null or p_secondary_target_player_id is null or p_target_player_id=p_secondary_target_player_id
      or p_target_player_id=v_player_id or p_secondary_target_player_id=v_player_id then
      raise exception 'ผู้ทำนายต้องเลือกผู้เล่น 2 คนที่ไม่ซ้ำกัน และห้ามเลือกตัวเอง' using errcode='22023';
    end if;
  elsif p_action_type='bodyguard_protect' then
    if v_role.role<>'bodyguard' then raise exception 'คุณไม่ใช่บอดี้การ์ด' using errcode='42501'; end if;
    if p_target_player_id is null or p_target_player_id=v_player_id then raise exception 'บอดี้การ์ดต้องเลือกผู้เล่นคนอื่น' using errcode='22023'; end if;
  elsif p_action_type='witch' or p_action_type='witch_pass' then
    if v_role.role<>'witch' then raise exception 'คุณไม่ใช่แม่มด' using errcode='42501'; end if;
    if p_action_type='witch_pass' and (p_target_player_id is not null or p_secondary_target_player_id is not null) then
      raise exception 'คำสั่งผ่านไม่ควรมีเป้าหมาย' using errcode='22023';
    end if;
    if p_action_type='witch' and p_target_player_id is null and p_secondary_target_player_id is null then
      raise exception 'เลือกยาหรือกดผ่านคืนนี้' using errcode='22023';
    end if;
    if p_target_player_id is not null and v_role.witch_heal_used then raise exception 'คุณใช้ยารักษาไปแล้ว' using errcode='55000'; end if;
    if p_secondary_target_player_id is not null and v_role.witch_poison_used then raise exception 'คุณใช้ยาพิษไปแล้ว' using errcode='55000'; end if;
    if p_target_player_id is not null and p_target_player_id=p_secondary_target_player_id then raise exception 'เลือกเป้าหมายยาสองชนิดซ้ำกันไม่ได้' using errcode='22023'; end if;
  else
    raise exception 'ไม่รู้จักคำสั่งกลางคืนนี้' using errcode='22023';
  end if;

  if p_target_player_id is not null then
    select exists(select 1 from private.werewolf_roles where room_id=p_room_id and player_id=p_target_player_id and is_alive) into v_target_alive;
    if not v_target_alive then raise exception 'เป้าหมายนี้ไม่อยู่ในเกมแล้ว' using errcode='22023'; end if;
  end if;
  if p_secondary_target_player_id is not null then
    select exists(select 1 from private.werewolf_roles where room_id=p_room_id and player_id=p_secondary_target_player_id and is_alive) into v_second_alive;
    if not v_second_alive then raise exception 'เป้าหมายนี้ไม่อยู่ในเกมแล้ว' using errcode='22023'; end if;
  end if;

  insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id,secondary_target_player_id)
  values(p_room_id,v_day,'night',v_player_id,p_action_type,p_target_player_id,p_secondary_target_player_id)
  on conflict(room_id,day_number,phase,actor_player_id)
  do update set action_type=excluded.action_type,target_player_id=excluded.target_player_id,
                secondary_target_player_id=excluded.secondary_target_player_id,created_at=now(),result_private=null;
  return jsonb_build_object('ok',true,'message','บันทึกการกระทำกลางคืนแล้ว');
end;
$$;

create or replace function private.resolve_werewolf_night(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_room public.game_rooms%rowtype;
  v_day integer;
  v_host_id uuid;
  v_wolf record;
  v_seer record;
  v_guard record;
  v_witch record;
  v_victim uuid;
  v_frame uuid;
  v_targets uuid[];
  v_role_name text;
  v_guard_target uuid;
  v_heal uuid;
  v_poison uuid;
  v_guard_id uuid;
  v_alive_count integer;
  v_wolf_count integer;
  v_village_count integer;
  v_announcement text:='';
  v_target_name text;
  v_target2_name text;
  v_public jsonb;
  v_scan jsonb;
  v_id uuid;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
  if not (select private.werewolf_is_host(p_room_id)) then raise exception 'เฉพาะ Host เท่านั้นที่สรุปกลางคืนได้' using errcode='42501'; end if;
  select * into v_room from public.game_rooms where id=p_room_id for update;
  if not found or v_room.status<>'playing' then raise exception 'ห้องนี้ไม่ได้กำลังเล่น' using errcode='55000'; end if;
  select (public_state->>'day_number')::int into v_day from public.game_sessions where room_id=p_room_id and phase='night';
  if v_day is null then raise exception 'ตอนนี้ไม่ใช่ช่วงกลางคืน' using errcode='55000'; end if;

  -- Auto-play abilities controlled by bots; human roles must submit their own choices.
  select wr.player_id,p.is_bot into v_wolf
  from private.werewolf_roles wr join public.players p on p.id=wr.player_id
  join public.room_players rp on rp.room_id=wr.room_id and rp.player_id=wr.player_id
  where wr.room_id=p_room_id and wr.role='werewolf' and wr.is_alive and rp.left_at is null
  order by rp.seat_no limit 1;
  if v_wolf.player_id is not null and v_wolf.is_bot and not exists(
    select 1 from private.werewolf_actions where room_id=p_room_id and day_number=v_day and phase='night' and action_type in ('wolf_attack','wolf_frame')
  ) then
    select wr.player_id into v_victim from private.werewolf_roles wr
    where wr.room_id=p_room_id and wr.is_alive and wr.team='village'
    order by random() limit 1;
    insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id)
    values(p_room_id,v_day,'night',v_wolf.player_id,case when random()<0.85 then 'wolf_attack' else 'wolf_frame' end,v_victim)
    on conflict do nothing;
  end if;

  for v_id in
    select wr.player_id from private.werewolf_roles wr
    join public.players p on p.id=wr.player_id
    where wr.room_id=p_room_id and wr.is_alive and p.is_bot and wr.role in ('seer','bodyguard')
  loop
    select wr.role into v_role_name from private.werewolf_roles wr where wr.room_id=p_room_id and wr.player_id=v_id;
    if v_role_name='seer' and not exists(select 1 from private.werewolf_actions where room_id=p_room_id and day_number=v_day and phase='night' and actor_player_id=v_id) then
      select array_agg(x.player_id) into v_targets
      from (select wr.player_id from private.werewolf_roles wr where wr.room_id=p_room_id and wr.is_alive and wr.player_id<>v_id order by random() limit 2) x;
      if coalesce(array_length(v_targets,1),0)=2 then
        insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id,secondary_target_player_id)
        values(p_room_id,v_day,'night',v_id,'seer_scan',v_targets[1],v_targets[2]);
      end if;
    elsif v_role_name='bodyguard' and not exists(select 1 from private.werewolf_actions where room_id=p_room_id and day_number=v_day and phase='night' and actor_player_id=v_id) then
      select wr.player_id into v_victim from private.werewolf_roles wr where wr.room_id=p_room_id and wr.is_alive and wr.player_id<>v_id order by random() limit 1;
      insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id)
      values(p_room_id,v_day,'night',v_id,'bodyguard_protect',v_victim);
    end if;
  end loop;

  select wa.* into v_wolf from private.werewolf_actions wa
  where wa.room_id=p_room_id and wa.day_number=v_day and wa.phase='night' and wa.action_type in ('wolf_attack','wolf_frame')
  order by wa.created_at limit 1;
  if v_wolf.actor_player_id is null then raise exception 'หมาป่ายังไม่ได้เลือกโจมตีหรือใส่ร้าย' using errcode='55000'; end if;

  select wa.* into v_seer from private.werewolf_actions wa
  join private.werewolf_roles wr on wr.room_id=wa.room_id and wr.player_id=wa.actor_player_id
  where wa.room_id=p_room_id and wa.day_number=v_day and wa.phase='night' and wa.action_type='seer_scan'
  limit 1;
  if v_seer.actor_player_id is null and exists(select 1 from private.werewolf_roles where room_id=p_room_id and role='seer' and is_alive) then
    raise exception 'ผู้ทำนายยังไม่ได้เลือกผู้เล่น 2 คน' using errcode='55000';
  end if;

  select wa.* into v_guard from private.werewolf_actions wa
  where wa.room_id=p_room_id and wa.day_number=v_day and wa.phase='night' and wa.action_type='bodyguard_protect' limit 1;
  if v_guard.actor_player_id is null and exists(select 1 from private.werewolf_roles where room_id=p_room_id and role='bodyguard' and is_alive) then
    raise exception 'บอดี้การ์ดยังไม่ได้เลือกคนที่จะปกป้อง' using errcode='55000';
  end if;

  select wa.* into v_witch from private.werewolf_actions wa
  where wa.room_id=p_room_id and wa.day_number=v_day and wa.phase='night' and wa.action_type in ('witch','witch_pass') limit 1;

  select wr.player_id into v_guard_id from private.werewolf_roles wr where wr.room_id=p_room_id and wr.role='bodyguard' and wr.is_alive;
  v_guard_target:=v_guard.target_player_id;
  if v_wolf.action_type='wolf_attack' then
    v_victim:=v_wolf.target_player_id;
    select nickname into v_target_name from public.players where id=v_victim;
    if v_witch.target_player_id=v_victim then
      v_announcement:=v_announcement||'แม่มดใช้ยารักษา ช่วยชีวิต '||coalesce(v_target_name,'ผู้เล่นคนหนึ่ง')||' ไว้ได้ ';
    elsif v_guard_id=v_victim and exists(select 1 from private.werewolf_roles where room_id=p_room_id and player_id=v_guard_id and not first_attack_survived) then
      update private.werewolf_roles set first_attack_survived=true,is_injured=true where room_id=p_room_id and player_id=v_guard_id;
      update public.werewolf_player_public set is_injured=true where room_id=p_room_id and player_id=v_guard_id;
      v_announcement:=v_announcement||'บอดี้การ์ดโดนทำร้ายสาหัส แต่ยังรอดจากการโจมตีครั้งแรก! ';
    elsif v_guard_target=v_victim and v_guard_id is not null and exists(select 1 from private.werewolf_roles where room_id=p_room_id and player_id=v_guard_id and not first_attack_survived) then
      update private.werewolf_roles set first_attack_survived=true,is_injured=true where room_id=p_room_id and player_id=v_guard_id;
      update public.werewolf_player_public set is_injured=true where room_id=p_room_id and player_id=v_guard_id;
      v_announcement:=v_announcement||'บอดี้การ์ดโดนทำร้ายสาหัสขณะปกป้องเพื่อน แต่ช่วยชีวิตเป้าหมายไว้ได้! ';
    else
      update private.werewolf_roles set is_alive=false where room_id=p_room_id and player_id=v_victim;
      update public.werewolf_player_public set is_alive=false where room_id=p_room_id and player_id=v_victim;
      v_announcement:=v_announcement||coalesce(v_target_name,'ผู้เล่นคนหนึ่ง')||' ถูกพบว่าเสียชีวิตในคืนนี้ ';
    end if;
  else
    v_frame:=v_wolf.target_player_id;
    select nickname into v_target_name from public.players where id=v_frame;
    v_announcement:=v_announcement||coalesce(v_target_name,'ผู้เล่นคนหนึ่ง')||' ถูกใส่ร้าย มีข่าวลือน่าสงสัยแพร่สะพัดไปทั่วหมู่บ้าน ';
  end if;

  if v_witch.secondary_target_player_id is not null then
    select nickname into v_target2_name from public.players where id=v_witch.secondary_target_player_id;
    update private.werewolf_roles set is_alive=false where room_id=p_room_id and player_id=v_witch.secondary_target_player_id;
    update public.werewolf_player_public set is_alive=false where room_id=p_room_id and player_id=v_witch.secondary_target_player_id;
    v_announcement:=v_announcement||'แม่มดใช้ยาพิษใส่ '||coalesce(v_target2_name,'ผู้เล่นคนหนึ่ง')||' ';
  end if;

  if v_witch.actor_player_id is not null and v_witch.action_type='witch' then
    update private.werewolf_roles
      set witch_heal_used=witch_heal_used or (v_witch.target_player_id is not null),
          witch_poison_used=witch_poison_used or (v_witch.secondary_target_player_id is not null)
    where room_id=p_room_id and player_id=v_witch.actor_player_id;
  end if;

  if v_seer.actor_player_id is not null then
    select jsonb_build_object('players',jsonb_agg(jsonb_build_object(
      'nickname',p.nickname,
      'result',case when p.id=v_frame then 'มีพิรุธ: ถูกใส่ร้าย'
                    when wr.team='werewolf' then 'ฝ่ายหมาป่า' else 'ฝ่ายชาวบ้าน' end
    ))) into v_scan
    from private.werewolf_actions wa
    join public.players p on p.id in (wa.target_player_id,wa.secondary_target_player_id)
    join private.werewolf_roles wr on wr.room_id=wa.room_id and wr.player_id=p.id
    where wa.id=v_seer.id;
    update private.werewolf_actions set result_private=v_scan where id=v_seer.id;
  end if;

  select count(*) filter(where team='werewolf' and is_alive),count(*) filter(where team='village' and is_alive)
  into v_wolf_count,v_village_count from private.werewolf_roles where room_id=p_room_id;

  v_public:=jsonb_build_object(
    'stage',case when v_wolf_count=0 or v_wolf_count>=v_village_count then 'ended' else 'day' end,
    'day_number',v_day,'announcement',coalesce(nullif(v_announcement,''),'เช้าวันใหม่มาถึงแล้ว ทุกคนออกมาพบกันที่ลานกลางหมู่บ้าน'),
    'framed_player_id',v_frame,'wolf_count',v_wolf_count
  );

  if v_wolf_count=0 then
    perform private.finish_werewolf_game(p_room_id,'village','ชาวบ้านชนะ! หมาป่าหมดหมู่บ้านแล้ว');
  elsif v_wolf_count>=v_village_count then
    perform private.finish_werewolf_game(p_room_id,'werewolf','หมาป่าชนะ! จำนวนหมาป่าครองเสียงข้างมากแล้ว');
  else
    update public.game_sessions set phase='day',public_state=v_public,updated_at=now(),version=version+1 where room_id=p_room_id;
  end if;

  return jsonb_build_object('ok',true,'announcement',v_announcement,'winner',case when v_wolf_count=0 then 'village' when v_wolf_count>=v_village_count then 'werewolf' else null end);
end;
$$;

create or replace function private.open_werewolf_voting(p_room_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $$
declare v_day integer; v_id uuid; v_target uuid;
begin
 if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
 if not (select private.werewolf_is_host(p_room_id)) then raise exception 'เฉพาะ Host เท่านั้นที่เปิดโหวตได้' using errcode='42501'; end if;
 select (public_state->>'day_number')::int into v_day from public.game_sessions where room_id=p_room_id and phase='day' for update;
 if v_day is null then raise exception 'ตอนนี้ยังเปิดโหวตไม่ได้' using errcode='55000'; end if;
 update public.game_sessions set phase='voting',public_state=public_state||jsonb_build_object('stage','voting','announcement','ถึงเวลาโหวตแล้ว เลือกผู้เล่นที่คิดว่าเป็นหมาป่า'),updated_at=now(),version=version+1 where room_id=p_room_id;
 for v_id in
   select wr.player_id from private.werewolf_roles wr join public.players p on p.id=wr.player_id
   where wr.room_id=p_room_id and wr.is_alive and p.is_bot
 loop
   select wr2.player_id into v_target from private.werewolf_roles wr2
   where wr2.room_id=p_room_id and wr2.is_alive and wr2.player_id<>v_id
   order by random() limit 1;
   insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id)
   values(p_room_id,v_day,'vote',v_id,case when v_target is null then 'skip_vote' else 'vote' end,v_target)
   on conflict(room_id,day_number,phase,actor_player_id) do nothing;
 end loop;
 return true;
end;
$$;

create or replace function private.submit_werewolf_vote(p_room_id uuid,p_target_player_id uuid default null)
returns boolean language plpgsql security definer set search_path=''
as $$
declare v_player_id uuid; v_day integer; v_alive boolean;
begin
 if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
 if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode='42501'; end if;
 v_player_id:=private.werewolf_player_id(p_room_id);
 select (public_state->>'day_number')::int into v_day from public.game_sessions where room_id=p_room_id and phase='voting';
 if v_day is null then raise exception 'ตอนนี้ไม่ใช่ช่วงโหวต' using errcode='55000'; end if;
 select is_alive into v_alive from private.werewolf_roles where room_id=p_room_id and player_id=v_player_id;
 if not coalesce(v_alive,false) then raise exception 'ผู้เล่นที่ตายแล้วโหวตไม่ได้' using errcode='42501'; end if;
 if p_target_player_id is not null and not exists(select 1 from private.werewolf_roles where room_id=p_room_id and player_id=p_target_player_id and is_alive) then raise exception 'เลือกผู้เล่นที่ยังอยู่ในเกมเท่านั้น' using errcode='22023'; end if;
 if p_target_player_id=v_player_id then raise exception 'ไม่สามารถโหวตตัวเองได้' using errcode='22023'; end if;
 insert into private.werewolf_actions(room_id,day_number,phase,actor_player_id,action_type,target_player_id)
 values(p_room_id,v_day,'vote',v_player_id,case when p_target_player_id is null then 'skip_vote' else 'vote' end,p_target_player_id)
 on conflict(room_id,day_number,phase,actor_player_id)
 do update set action_type=excluded.action_type,target_player_id=excluded.target_player_id,created_at=now();
 return true;
end;
$$;

create or replace function private.resolve_werewolf_vote(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
 v_day integer;
 v_alive integer;
 v_cast integer;
 v_target uuid;
 v_votes integer;
 v_name text;
 v_wolves integer;
 v_villagers integer;
 v_winner text;
 v_announcement text;
 v_next_day integer;
begin
 if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode='28000'; end if;
 if not (select private.werewolf_is_host(p_room_id)) then raise exception 'เฉพาะ Host เท่านั้นที่สรุปผลโหวตได้' using errcode='42501'; end if;
 select (public_state->>'day_number')::int into v_day from public.game_sessions where room_id=p_room_id and phase='voting' for update;
 if v_day is null then raise exception 'ตอนนี้ไม่ใช่ช่วงโหวต' using errcode='55000'; end if;
 select count(*) into v_alive from private.werewolf_roles where room_id=p_room_id and is_alive;
 select count(*) into v_cast from private.werewolf_actions where room_id=p_room_id and day_number=v_day and phase='vote';
 if v_cast<=v_alive/2 then raise exception 'คะแนนยังไม่เกินครึ่งหนึ่งของผู้เล่นที่ยังอยู่' using errcode='55000'; end if;

 select wa.target_player_id,count(*)::int into v_target,v_votes
 from private.werewolf_actions wa
 where wa.room_id=p_room_id and wa.day_number=v_day and wa.phase='vote' and wa.action_type='vote' and wa.target_player_id is not null
 group by wa.target_player_id
 order by count(*) desc,random() limit 1;

 if v_target is not null and v_votes>v_alive/2 then
   update private.werewolf_roles set is_alive=false where room_id=p_room_id and player_id=v_target;
   update public.werewolf_player_public set is_alive=false where room_id=p_room_id and player_id=v_target;
   select nickname into v_name from public.players where id=v_target;
   v_announcement:='ที่ประชุมโหวตให้ '||coalesce(v_name,'ผู้เล่นคนหนึ่ง')||' ออกจากหมู่บ้าน';
 else
   v_announcement:='คะแนนไม่ถึงเสียงข้างมาก ไม่มีใครถูกโหวตออกในวันนี้';
 end if;

 select count(*) filter(where team='werewolf' and is_alive),count(*) filter(where team='village' and is_alive)
 into v_wolves,v_villagers from private.werewolf_roles where room_id=p_room_id;
 if v_wolves=0 then v_winner:='village';
 elsif v_wolves>=v_villagers then v_winner:='werewolf';
 end if;

 if v_winner is not null then
   perform private.finish_werewolf_game(p_room_id,v_winner,
     case when v_winner='village' then 'ชาวบ้านชนะ! หมาป่าถูกกำจัดหมดแล้ว' else 'หมาป่าชนะ! จำนวนหมาป่าครองเสียงข้างมากแล้ว' end);
 else
   v_next_day:=v_day+1;
   update public.game_sessions
   set phase='night',
       public_state=jsonb_build_object('stage','night','day_number',v_next_day,'announcement',v_announcement,'framed_player_id',null,'wolf_count',v_wolves),
       updated_at=now(),version=version+1
   where room_id=p_room_id;
 end if;

 return jsonb_build_object('ok',true,'announcement',v_announcement,'eliminated_player_id',v_target,'winner',v_winner);
end;
$$;

-- Public RPC wrappers are invoker functions; all role and action data remains behind private security-definer routines.
create or replace function public.get_werewolf_state(p_room_id uuid)
returns jsonb language sql security invoker set search_path=''
as $$ select private.get_werewolf_state(p_room_id); $$;
create or replace function public.get_my_werewolf_role(p_room_id uuid)
returns jsonb language sql security invoker set search_path=''
as $$ select private.get_my_werewolf_role(p_room_id); $$;
create or replace function public.submit_werewolf_night_action(p_room_id uuid,p_action_type text,p_target_player_id uuid default null,p_secondary_target_player_id uuid default null)
returns jsonb language sql security invoker set search_path=''
as $$ select private.submit_werewolf_night_action(p_room_id,p_action_type,p_target_player_id,p_secondary_target_player_id); $$;
create or replace function public.resolve_werewolf_night(p_room_id uuid)
returns jsonb language sql security invoker set search_path=''
as $$ select private.resolve_werewolf_night(p_room_id); $$;
create or replace function public.open_werewolf_voting(p_room_id uuid)
returns boolean language sql security invoker set search_path=''
as $$ select private.open_werewolf_voting(p_room_id); $$;
create or replace function public.submit_werewolf_vote(p_room_id uuid,p_target_player_id uuid default null)
returns boolean language sql security invoker set search_path=''
as $$ select private.submit_werewolf_vote(p_room_id,p_target_player_id); $$;
create or replace function public.resolve_werewolf_vote(p_room_id uuid)
returns jsonb language sql security invoker set search_path=''
as $$ select private.resolve_werewolf_vote(p_room_id); $$;

revoke all on function private.werewolf_is_host(uuid) from public,anon;
revoke all on function private.werewolf_player_id(uuid) from public,anon;
revoke all on function private.finish_werewolf_game(uuid,text,text) from public,anon;
revoke all on function private.initialize_werewolf_game(uuid) from public,anon;
revoke all on function private.get_werewolf_state(uuid) from public,anon;
revoke all on function private.get_my_werewolf_role(uuid) from public,anon;
revoke all on function private.submit_werewolf_night_action(uuid,text,uuid,uuid) from public,anon;
revoke all on function private.resolve_werewolf_night(uuid) from public,anon;
revoke all on function private.open_werewolf_voting(uuid) from public,anon;
revoke all on function private.submit_werewolf_vote(uuid,uuid) from public,anon;
revoke all on function private.resolve_werewolf_vote(uuid) from public,anon;
grant usage on schema private to authenticated;
grant execute on function private.get_werewolf_state(uuid) to authenticated;
grant execute on function private.get_my_werewolf_role(uuid) to authenticated;
grant execute on function private.submit_werewolf_night_action(uuid,text,uuid,uuid) to authenticated;
grant execute on function private.resolve_werewolf_night(uuid) to authenticated;
grant execute on function private.open_werewolf_voting(uuid) to authenticated;
grant execute on function private.submit_werewolf_vote(uuid,uuid) to authenticated;
grant execute on function private.resolve_werewolf_vote(uuid) to authenticated;

revoke all on function public.get_werewolf_state(uuid) from public,anon;
revoke all on function public.get_my_werewolf_role(uuid) from public,anon;
revoke all on function public.submit_werewolf_night_action(uuid,text,uuid,uuid) from public,anon;
revoke all on function public.resolve_werewolf_night(uuid) from public,anon;
revoke all on function public.open_werewolf_voting(uuid) from public,anon;
revoke all on function public.submit_werewolf_vote(uuid,uuid) from public,anon;
revoke all on function public.resolve_werewolf_vote(uuid) from public,anon;
grant execute on function public.get_werewolf_state(uuid) to authenticated;
grant execute on function public.get_my_werewolf_role(uuid) to authenticated;
grant execute on function public.submit_werewolf_night_action(uuid,text,uuid,uuid) to authenticated;
grant execute on function public.resolve_werewolf_night(uuid) to authenticated;
grant execute on function public.open_werewolf_voting(uuid) to authenticated;
grant execute on function public.submit_werewolf_vote(uuid,uuid) to authenticated;
grant execute on function public.resolve_werewolf_vote(uuid) to authenticated;

-- Realtime game session phase changes for all room members.
do $$
begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='game_sessions') then
  alter publication supabase_realtime add table public.game_sessions;
 end if;
end $$;
