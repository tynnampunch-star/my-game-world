-- MWG_015_RESTORE_RLS_HELPER_EXECUTE.sql
-- RLS policy expressions call these private SECURITY DEFINER helpers.
-- Authenticated users need EXECUTE so the policies can evaluate them.
grant execute on function private.is_current_user_in_room(uuid) to authenticated;
grant execute on function private.can_view_player(uuid) to authenticated;
