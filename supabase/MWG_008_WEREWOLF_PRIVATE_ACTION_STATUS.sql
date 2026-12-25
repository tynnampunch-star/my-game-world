-- MWG_008_WEREWOLF_PRIVATE_ACTION_STATUS
-- Returns only the authenticated player's own current action state and wolf pack names.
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
