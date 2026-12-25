-- MWG_010_CENTRAL_MACHINE_HOST
-- Keep this SQL file. Applied to project vkwjazsgkteuyhnlcois.
-- The central machine owns rooms but is never a seated player.
-- Rooms start automatically when the minimum player count is met and every player is ready.
-- WEREWOLF phases are advanced by the central-machine heartbeat.

create unique index if not exists players_central_machine_singleton_uidx
  on public.players(nickname)
  where is_bot = true and auth_user_id is null and nickname = 'CENTRAL MACHINE';

insert into public.players(nickname, is_bot, last_seen_at)
values ('CENTRAL MACHINE', true, now())
on conflict do nothing;

create or replace function private.werewolf_is_host(p_room_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.game_rooms gr
    join public.players p on p.id = gr.host_player_id
    where gr.id = p_room_id and p.nickname = 'CENTRAL MACHINE'
      and p.is_bot = true and p.auth_user_id is null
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
  v_machine_id uuid;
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

  insert into public.players(nickname, is_bot, last_seen_at)
  values ('CENTRAL MACHINE', true, now())
  on conflict do nothing;

  select id into v_machine_id from public.players
  where nickname = 'CENTRAL MACHINE' and is_bot = true and auth_user_id is null
  limit 1;

  if v_machine_id is null then raise exception 'ไม่สามารถเตรียมเครื่องกลางได้' using errcode = 'P0001'; end if;

  loop
    v_try := v_try + 1;
    if v_try > 10 then raise exception 'ไม่สามารถสร้างรหัสห้องได้ กรุณาลองอีกครั้ง'; end if;
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    insert into public.game_rooms(game_id, room_code, host_player_id, max_players, settings)
    values (v_game.id, v_code, v_machine_id, p_max_players,
            jsonb_build_object('game_slug', v_game.slug, 'central_machine', true))
    on conflict on constraint game_rooms_room_code_key do nothing
    returning id into v_room_id;
    exit when v_room_id is not null;
  end loop;

  -- Room creator joins as a normal player, not Host.
  insert into public.room_players(room_id, player_id, seat_no, is_ready)
  values (v_room_id, v_player_id, 1, false);

  insert into public.game_sessions(room_id, game_id, phase, public_state)
  values (v_room_id, v_game.id, 'lobby',
          jsonb_build_object('stage', 'lobby', 'machine_owner', 'central'));

  return query select v_room_id, v_code;
end;
$$;

create or replace function private.start_game_room(p_room_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_room public.game_rooms%rowtype;
  v_game public.games%rowtype;
  v_count integer;
  v_ready integer;
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  select * into v_room from public.game_rooms where id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'ห้องนี้ไม่ได้อยู่ในสถานะรอผู้เล่น' using errcode = '55000'; end if;

  if not exists (
    select 1 from public.players p where p.id = v_room.host_player_id
      and p.nickname = 'CENTRAL MACHINE' and p.is_bot = true and p.auth_user_id is null
  ) then raise exception 'ห้องนี้ไม่ได้ถูกดูแลโดยเครื่องกลาง' using errcode = '42501'; end if;

  select * into v_game from public.games where id = v_room.game_id;
  select count(*), count(*) filter (where is_ready) into v_count, v_ready
  from public.room_players where room_id = p_room_id and left_at is null;

  if v_count < v_game.min_players then raise exception 'ผู้เล่นยังไม่ครบขั้นต่ำของเกมนี้' using errcode = '55000'; end if;
  if v_ready <> v_count then raise exception 'ผู้เล่นทุกคนต้องกดพร้อมก่อนเครื่องกลางเริ่มเกม' using errcode = '55000'; end if;

  update public.game_rooms set status = 'playing', updated_at = now() where id = p_room_id;
  update public.game_sessions
  set phase = 'setup', public_state = jsonb_build_object('stage', 'setup', 'machine_owner', 'central'),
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
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then
    raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501';
  end if;

  select id into v_player_id from public.players where auth_user_id = v_uid;
  if v_player_id is null then raise exception 'ไม่พบข้อมูลผู้เล่น' using errcode = 'P0002'; end if;

  update public.room_players rp set is_ready = p_is_ready
  from public.game_rooms gr
  where rp.room_id = p_room_id and rp.player_id = v_player_id and rp.left_at is null
    and gr.id = rp.room_id and gr.status = 'waiting';
  if not found then raise exception 'ไม่สามารถเปลี่ยนสถานะพร้อมได้' using errcode = '55000'; end if;

  select g.min_players, gr.status into v_game_min, v_status
  from public.game_rooms gr join public.games g on g.id = gr.game_id
  where gr.id = p_room_id;

  select count(*), count(*) filter (where is_ready) into v_count, v_ready
  from public.room_players where room_id = p_room_id and left_at is null;

  if v_status = 'waiting' and v_count >= v_game_min and v_ready = v_count then
    perform private.start_game_room(p_room_id);
  end if;
  return true;
end;
$$;

create or replace function private.add_room_bots(p_room_id uuid, p_count integer)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms%rowtype;
  v_count integer;
  v_to_add integer;
  v_seat integer;
  v_i integer;
  v_player_id uuid;
  v_names text[] := array['BOT • MALI','BOT • TONG','BOT • STORM','BOT • EGG','BOT • TEA','BOT • ORANGE',
                          'BOT • PIG','BOT • CHAOS','BOT • SPY','BOT • DETECTIVE','BOT • SHADOW','BOT • JOKER'];
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนจัดการบอท' using errcode = '28000'; end if;
  if p_count is null or p_count < 1 or p_count > 12 then raise exception 'จำนวนบอทต้องอยู่ระหว่าง 1–12 ตัว' using errcode = '22023'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501'; end if;

  select gr.* into v_room from public.game_rooms gr where gr.id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'เพิ่มบอทได้เฉพาะห้องที่กำลังรอผู้เล่น' using errcode = '55000'; end if;

  select count(*), coalesce(max(rp.seat_no), 0) into v_count, v_seat
  from public.room_players rp where rp.room_id = p_room_id and rp.left_at is null;
  v_to_add := least(p_count, v_room.max_players - v_count);
  if v_to_add <= 0 then raise exception 'ห้องเต็มแล้ว ไม่มีที่ว่างสำหรับบอท' using errcode = '54000'; end if;

  for v_i in 1..v_to_add loop
    insert into public.players(nickname, is_bot, last_seen_at)
    values (v_names[1 + ((v_i - 1) % array_length(v_names, 1))], true, now())
    returning id into v_player_id;
    insert into public.room_players(room_id, player_id, seat_no, is_ready)
    values (p_room_id, v_player_id, v_seat + v_i, true);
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
  v_removed integer := 0;
begin
  if v_uid is null then raise exception 'กรุณาเข้าสู่ระบบก่อนจัดการบอท' using errcode = '28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501'; end if;

  select gr.* into v_room from public.game_rooms gr where gr.id = p_room_id for update;
  if not found then raise exception 'ไม่พบห้องนี้' using errcode = 'P0002'; end if;
  if v_room.status <> 'waiting' then raise exception 'ลบบอทได้เฉพาะห้องที่กำลังรอผู้เล่น' using errcode = '55000'; end if;

  with removed_members as (
    delete from public.room_players rp using public.players p
    where rp.room_id = p_room_id and rp.left_at is null and p.id = rp.player_id
      and p.is_bot = true and p.nickname <> 'CENTRAL MACHINE'
    returning rp.player_id
  )
  delete from public.players p using removed_members rm where p.id = rm.player_id;

  get diagnostics v_removed = row_count;
  return v_removed;
end;
$$;

create or replace function private.central_machine_tick(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_phase text;
  v_room_status text;
  v_game_slug text;
  v_machine_host uuid;
  v_updated_at timestamptz;
  v_min_players integer;
  v_count integer;
  v_ready integer;
  v_day integer;
  v_alive integer;
  v_votes integer;
  v_leader uuid;
  v_leader_is_bot boolean;
  v_target uuid;
  v_actor record;
  v_targets uuid[];
begin
  if auth.uid() is null then raise exception 'กรุณาเข้าสู่ระบบก่อน' using errcode = '28000'; end if;
  if not (select private.is_current_user_in_room(p_room_id)) then raise exception 'คุณไม่ได้อยู่ในห้องนี้' using errcode = '42501'; end if;

  select gs.phase, gs.updated_at, gr.status, gr.host_player_id, g.slug, g.min_players
  into v_phase, v_updated_at, v_room_status, v_machine_host, v_game_slug, v_min_players
  from public.game_sessions gs
  join public.game_rooms gr on gr.id = gs.room_id
  join public.games g on g.id = gr.game_id
  where gs.room_id = p_room_id
  for update of gs;

  if not found then raise exception 'ไม่พบสถานะเกมของห้องนี้' using errcode = 'P0002'; end if;
  if not exists (
    select 1 from public.players p where p.id = v_machine_host
      and p.nickname = 'CENTRAL MACHINE' and p.is_bot = true and p.auth_user_id is null
  ) then raise exception 'ห้องนี้ไม่ได้ถูกดูแลโดยเครื่องกลาง' using errcode = '42501'; end if;

  if v_room_status = 'waiting' then
    select count(*), count(*) filter (where is_ready) into v_count, v_ready
    from public.room_players where room_id = p_room_id and left_at is null;
    if v_count >= v_min_players and v_ready = v_count then
      perform private.start_game_room(p_room_id);
      return jsonb_build_object('ok', true, 'machine_action', 'started_game');
    end if;
    return jsonb_build_object('ok', true, 'machine_action', 'waiting_for_players');
  end if;

  if v_room_status <> 'playing' or v_game_slug <> 'werewolf' then
    return jsonb_build_object('ok', true, 'machine_action', 'idle');
  end if;

  v_day := coalesce((select (gs.public_state->>'day_number')::integer
                     from public.game_sessions gs where gs.room_id = p_room_id), 1);

  if v_phase = 'night' and now() >= v_updated_at + interval '30 seconds' then
    select wr.player_id, p.is_bot into v_leader, v_leader_is_bot
    from private.werewolf_roles wr
    join public.players p on p.id = wr.player_id
    join public.room_players rp on rp.room_id = wr.room_id and rp.player_id = wr.player_id
    where wr.room_id = p_room_id and wr.role = 'werewolf' and wr.is_alive and rp.left_at is null
    order by rp.seat_no limit 1;

    if v_leader is not null and not coalesce(v_leader_is_bot, false)
      and not exists (
        select 1 from private.werewolf_actions wa
        where wa.room_id = p_room_id and wa.day_number = v_day and wa.phase = 'night'
          and wa.action_type in ('wolf_attack', 'wolf_frame')
      ) then
      select wr.player_id into v_target
      from private.werewolf_roles wr
      where wr.room_id = p_room_id and wr.is_alive and wr.team = 'village'
      order by random() limit 1;
      if v_target is not null then
        insert into private.werewolf_actions(room_id, day_number, phase, actor_player_id, action_type, target_player_id)
        values (p_room_id, v_day, 'night', v_leader, 'wolf_attack', v_target)
        on conflict (room_id, day_number, phase, actor_player_id) do nothing;
      end if;
    end if;

    for v_actor in
      select wr.player_id, wr.role
      from private.werewolf_roles wr join public.players p on p.id = wr.player_id
      where wr.room_id = p_room_id and wr.is_alive and not p.is_bot
        and wr.role in ('seer', 'bodyguard', 'witch')
    loop
      if not exists (
        select 1 from private.werewolf_actions wa
        where wa.room_id = p_room_id and wa.day_number = v_day and wa.phase = 'night'
          and wa.actor_player_id = v_actor.player_id
      ) then
        if v_actor.role = 'seer' then
          select array_agg(t.player_id) into v_targets
          from (
            select wr.player_id from private.werewolf_roles wr
            where wr.room_id = p_room_id and wr.is_alive and wr.player_id <> v_actor.player_id
            order by random() limit 2
          ) t;
          if coalesce(array_length(v_targets, 1), 0) = 2 then
            insert into private.werewolf_actions(room_id, day_number, phase, actor_player_id, action_type,
              target_player_id, secondary_target_player_id)
            values (p_room_id, v_day, 'night', v_actor.player_id, 'seer_scan', v_targets[1], v_targets[2])
            on conflict (room_id, day_number, phase, actor_player_id) do nothing;
          end if;
        elsif v_actor.role = 'bodyguard' then
          select wr.player_id into v_target
          from private.werewolf_roles wr
          where wr.room_id = p_room_id and wr.is_alive and wr.player_id <> v_actor.player_id
          order by random() limit 1;
          if v_target is not null then
            insert into private.werewolf_actions(room_id, day_number, phase, actor_player_id, action_type, target_player_id)
            values (p_room_id, v_day, 'night', v_actor.player_id, 'bodyguard_protect', v_target)
            on conflict (room_id, day_number, phase, actor_player_id) do nothing;
          end if;
        elsif v_actor.role = 'witch' then
          insert into private.werewolf_actions(room_id, day_number, phase, actor_player_id, action_type)
          values (p_room_id, v_day, 'night', v_actor.player_id, 'witch_pass')
          on conflict (room_id, day_number, phase, actor_player_id) do nothing;
        end if;
      end if;
    end loop;

    perform private.resolve_werewolf_night(p_room_id);
    return jsonb_build_object('ok', true, 'machine_action', 'resolved_night');
  end if;

  if v_phase = 'day' and now() >= v_updated_at + interval '45 seconds' then
    perform private.open_werewolf_voting(p_room_id);
    return jsonb_build_object('ok', true, 'machine_action', 'opened_voting');
  end if;

  if v_phase = 'voting' then
    select count(*) into v_alive from private.werewolf_roles where room_id = p_room_id and is_alive;
    select count(*) into v_votes from private.werewolf_actions
    where room_id = p_room_id and day_number = v_day and phase = 'vote';

    if v_votes > floor(v_alive::numeric / 2)::integer then
      perform private.resolve_werewolf_vote(p_room_id);
      return jsonb_build_object('ok', true, 'machine_action', 'resolved_vote');
    end if;

    if now() >= v_updated_at + interval '30 seconds' then
      insert into private.werewolf_actions(room_id, day_number, phase, actor_player_id, action_type, target_player_id)
      select p_room_id, v_day, 'vote', wr.player_id, 'skip_vote', null
      from private.werewolf_roles wr
      where wr.room_id = p_room_id and wr.is_alive
        and not exists (
          select 1 from private.werewolf_actions wa
          where wa.room_id = p_room_id and wa.day_number = v_day and wa.phase = 'vote'
            and wa.actor_player_id = wr.player_id
        )
      on conflict (room_id, day_number, phase, actor_player_id) do nothing;

      perform private.resolve_werewolf_vote(p_room_id);
      return jsonb_build_object('ok', true, 'machine_action', 'closed_voting_window');
    end if;
  end if;

  return jsonb_build_object('ok', true, 'machine_action', 'idle');
end;
$$;

create or replace function public.central_machine_tick(p_room_id uuid)
returns jsonb language sql security invoker set search_path = ''
as $$
  select private.central_machine_tick(p_room_id);
$$;

revoke all on function private.start_game_room(uuid) from public, anon, authenticated;
revoke all on function public.start_game_room(uuid) from public, anon, authenticated;
revoke all on function private.resolve_werewolf_night(uuid) from public, anon, authenticated;
revoke all on function private.open_werewolf_voting(uuid) from public, anon, authenticated;
revoke all on function private.resolve_werewolf_vote(uuid) from public, anon, authenticated;
revoke all on function public.resolve_werewolf_night(uuid) from public, anon, authenticated;
revoke all on function public.open_werewolf_voting(uuid) from public, anon, authenticated;
revoke all on function public.resolve_werewolf_vote(uuid) from public, anon, authenticated;

revoke all on function private.central_machine_tick(uuid) from public, anon, authenticated;
revoke all on function public.central_machine_tick(uuid) from public, anon;
grant execute on function public.central_machine_tick(uuid) to authenticated;

grant execute on function private.create_game_room(text, integer) to authenticated;
grant execute on function private.set_room_ready(uuid, boolean) to authenticated;
grant execute on function private.add_room_bots(uuid, integer) to authenticated;
grant execute on function private.remove_room_bots(uuid) to authenticated;
revoke all on function public.add_room_bots(uuid, integer) from public, anon;
revoke all on function public.remove_room_bots(uuid) from public, anon;
grant execute on function public.add_room_bots(uuid, integer) to authenticated;
grant execute on function public.remove_room_bots(uuid) to authenticated;
