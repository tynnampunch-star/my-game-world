-- MWG_011_CENTRAL_MACHINE_RPC_SECURITY
-- Keep this SQL file. Applied to project vkwjazsgkteuyhnlcois.
-- The public heartbeat wrapper executes as its definer while preserving auth.uid().

create or replace function public.central_machine_tick(p_room_id uuid)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select private.central_machine_tick(p_room_id);
$$;

revoke all on function public.central_machine_tick(uuid) from public, anon;
grant execute on function public.central_machine_tick(uuid) to authenticated;
