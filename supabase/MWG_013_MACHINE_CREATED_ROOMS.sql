-- MWG_013_MACHINE_CREATED_ROOMS
-- Keep this SQL file. Applied to project vkwjazsgkteuyhnlcois.
-- The creator requests a room but is not automatically enrolled as a player.
-- Anyone, including the creator, must explicitly join through the room code.

alter table public.game_rooms
  add column if not exists created_by uuid references auth.users(id) on delete set null;

create index if not exists game_rooms_created_by_idx
  on public.game_rooms(created_by)
  where created_by is not null;

drop policy if exists "Members can view their active rooms" on public.game_rooms;
create policy "Members and creators can view their active rooms"
on public.game_rooms
for select to authenticated
using (
  (select private.is_current_user_in_room(id))
  or created_by = (select auth.uid())
);

create or replace function private.create_game_room(p_game_slug text, p_max_players integer)
returns table(room_id uuid, room_code text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_game public.games%rowtype;
  v_machine_id uuid;
  v_room_id uuid;
  v_code text;
  v_try integer := 0;
begin
  if v_uid is null then
    raise exception 'กรุณาเข้าสู่ระบบก่อนสร้างห้อง' using errcode = '28000';
  end if;

  select * into v_profile from public.profiles where id = v_uid;
  if not found or length(trim(coalesce(v_profile.nickname, ''))) = 0 or v_profile.nickname = 'PLAYER' then
    raise exception 'กรุณาตั้งชื่อสมาชิกก่อนสร้างห้อง' using errcode = '23514';
  end if;

  select * into v_game
  from public.games
  where slug = lower(trim(p_game_slug)) and status = 'published';
  if not found then
    raise exception 'ไม่พบเกมนี้หรือเกมยังไม่เปิดให้บริการ' using errcode = 'P0002';
  end if;

  if v_game.slug = 'werewolf' then
    if p_max_players < 5 or p_max_players > 12 then
      raise exception 'WEREWOLF รองรับผู้เล่น 5–12 คน' using errcode = '22023';
    end if;
  elsif v_game.slug = 'cs-files' then
    if p_max_players <> 4 then
      raise exception 'C.S. FILES กำหนดผู้เล่น 4 คน' using errcode = '22023';
    end if;
  elsif p_max_players < v_game.min_players or p_max_players > v_game.max_players then
    raise exception 'จำนวนผู้เล่นไม่อยู่ในช่วงที่เกมกำหนด' using errcode = '22023';
  end if;

  insert into public.players(nickname, is_bot, last_seen_at)
  values ('CENTRAL MACHINE', true, now())
  on conflict do nothing;

  select id into v_machine_id
  from public.players
  where nickname = 'CENTRAL MACHINE'
    and is_bot = true
    and auth_user_id is null
  limit 1;

  if v_machine_id is null then
    raise exception 'ไม่สามารถเตรียมเครื่องกลางได้' using errcode = 'P0001';
  end if;

  loop
    v_try := v_try + 1;
    if v_try > 10 then
      raise exception 'ไม่สามารถสร้างรหัสห้องได้ กรุณาลองอีกครั้ง';
    end if;

    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    insert into public.game_rooms(game_id, room_code, host_player_id, max_players, settings, created_by)
    values (
      v_game.id,
      v_code,
      v_machine_id,
      p_max_players,
      jsonb_build_object('game_slug', v_game.slug, 'central_machine', true),
      v_uid
    )
    on conflict on constraint game_rooms_room_code_key do nothing
    returning id into v_room_id;

    exit when v_room_id is not null;
  end loop;

  -- No player row or room_players seat is created for the room creator.
  insert into public.game_sessions(room_id, game_id, phase, public_state)
  values (
    v_room_id,
    v_game.id,
    'lobby',
    jsonb_build_object('stage', 'lobby', 'machine_owner', 'central')
  );

  return query select v_room_id, v_code;
end;
$$;

grant execute on function private.create_game_room(text, integer) to authenticated;
