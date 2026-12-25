-- MWG_014_ROOM_CREATOR_CAN_VIEW_PLAYERS.sql
-- Let the account that created a machine-owned room read its active roster
-- without being required to occupy a player seat.

create or replace function private.is_current_user_in_room(p_room_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select
    exists (
      select 1
      from public.room_players rp
      join public.players p on p.id = rp.player_id
      where rp.room_id = p_room_id
        and rp.left_at is null
        and p.auth_user_id = (select auth.uid())
    )
    or exists (
      select 1
      from public.game_rooms gr
      where gr.id = p_room_id
        and gr.created_by = (select auth.uid())
    );
$function$;

create or replace function private.can_view_player(p_player_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select
    exists (
      select 1
      from public.room_players target_rp
      join public.room_players my_rp
        on my_rp.room_id = target_rp.room_id
       and my_rp.left_at is null
      join public.players my_player on my_player.id = my_rp.player_id
      where target_rp.player_id = p_player_id
        and target_rp.left_at is null
        and my_player.auth_user_id = (select auth.uid())
    )
    or exists (
      select 1
      from public.room_players target_rp
      join public.game_rooms gr on gr.id = target_rp.room_id
      where target_rp.player_id = p_player_id
        and target_rp.left_at is null
        and gr.created_by = (select auth.uid())
    );
$function$;

-- Revoke direct invocation until the follow-up migration grants execution
-- required by the RLS policy expressions.
revoke all on function private.is_current_user_in_room(uuid) from public, anon, authenticated;
revoke all on function private.can_view_player(uuid) from public, anon, authenticated;
