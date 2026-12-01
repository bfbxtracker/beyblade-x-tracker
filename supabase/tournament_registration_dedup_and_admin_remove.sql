-- BFB X Tracker: registration deduplication and authorized tournament participant removal.
-- Apply after the tournament registration tables/functions have been created.

create unique index if not exists tournament_registrations_one_anonymous_guest_name_per_tournament
  on public.tournament_registrations (tournament_id, lower(btrim(real_name)))
  where player_id is null and user_id is null;

create or replace function public.submit_tournament_registration(
  p_blader_name text default null,
  p_real_name text default null,
  p_deck jsonb default '[]'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_settings public.tournament_registration_settings%rowtype;
  v_player public.players%rowtype;
  v_registration_id uuid;
  v_user_id uuid := auth.uid();
  v_is_verified boolean := false;
  v_blader_name text;
  v_real_name text;
  v_deck jsonb := '[]'::jsonb;
begin
  select * into v_settings from public.tournament_registration_settings where id = true;
  if not found or not v_settings.is_open or v_settings.tournament_id is null
     or (v_settings.closes_at is not null and v_settings.closes_at <= now()) then
    raise exception using errcode = 'P0001', message = 'Tournament registration is currently closed.';
  end if;

  if v_user_id is not null then
    v_is_verified := coalesce(public.is_bx_approved_viewer(), false)
      or coalesce(public.is_bx_admin(), false);
  end if;

  if v_is_verified then
    select * into v_player from public.players where auth_user_id = v_user_id;
    if not found then
      raise exception using errcode = '42501', message = 'Your approved account is not linked to a Blader profile.';
    end if;
    if exists (
      select 1 from public.tournament_registrations r
      where r.tournament_id = v_settings.tournament_id and r.player_id = v_player.id
    ) then
      raise exception using errcode = '23505', message = 'This Blader is already registered for this tournament.';
    end if;

    v_blader_name := coalesce(nullif(btrim(p_blader_name), ''), v_player.name);
    if v_blader_name <> v_player.name then
      raise exception using errcode = '42501', message = 'You can only register using your linked Blader profile.';
    end if;
    v_real_name := coalesce(nullif(btrim(v_player.viewer_name), ''), nullif(btrim(p_real_name), ''), v_player.name);

    if jsonb_typeof(coalesce(p_deck, '[]'::jsonb)) <> 'array' then
      raise exception using errcode = '22023', message = 'Deck selection is invalid.';
    end if;
    if jsonb_array_length(coalesce(p_deck, '[]'::jsonb)) > 0 then
      select d.deck into v_deck from public.tournament_registration_deck_drafts d
      where d.user_id = v_user_id and d.player_id = v_player.id and d.tournament_id = v_settings.tournament_id;
      if not found then
        raise exception using errcode = '22023', message = 'Save your tournament deck before submitting registration.';
      end if;
    else
      v_deck := '[]'::jsonb;
    end if;

    insert into public.tournament_registrations(
      tournament_id, player_id, user_id, blader_name, real_name, registration_type, deck
    ) values (
      v_settings.tournament_id, v_player.id, v_user_id, v_player.name, v_real_name, 'verified', v_deck
    ) returning id into v_registration_id;

    insert into public.tournament_participants(tournament_id, player_id, deck)
    values (v_settings.tournament_id, v_player.id, '[]'::jsonb)
    on conflict (tournament_id, player_id) do nothing;
  else
    v_real_name := nullif(btrim(p_real_name), '');
    if v_real_name is null or length(v_real_name) > 100 then
      raise exception using errcode = '22023', message = 'Your real name is required (maximum 100 characters).';
    end if;

    if v_user_id is not null and exists (
      select 1 from public.tournament_registrations r
      where r.tournament_id = v_settings.tournament_id and r.player_id is null and r.user_id = v_user_id
    ) then
      raise exception using errcode = '23505', message = 'You have already registered for this tournament.';
    end if;
    if v_user_id is null and exists (
      select 1 from public.tournament_registrations r
      where r.tournament_id = v_settings.tournament_id and r.player_id is null and r.user_id is null
        and lower(btrim(r.real_name)) = lower(v_real_name)
    ) then
      raise exception using errcode = '23505', message = 'This name is already registered for this tournament.';
    end if;

    v_blader_name := v_real_name;
    insert into public.tournament_registrations(
      tournament_id, user_id, blader_name, real_name, registration_type, deck
    ) values (
      v_settings.tournament_id, v_user_id, v_blader_name, v_real_name, 'guest', '[]'::jsonb
    ) returning id into v_registration_id;
  end if;

  return v_registration_id;
exception
  when unique_violation then
    raise exception using errcode = '23505', message = 'This player has already registered for this tournament.';
end;
$function$;

create or replace function public.get_active_tournament_registration()
returns jsonb
language sql
stable
security definer
set search_path to ''
as $function$
  select case
    when s.id is null then jsonb_build_object('is_open', false, 'is_registered', false)
    else jsonb_build_object(
      'is_open', s.is_open and (s.closes_at is null or s.closes_at > now()),
      'tournament_id', s.tournament_id,
      'event_date', s.event_date,
      'event_start_time', s.event_start_time,
      'event_end_time', s.event_end_time,
      'venue', s.venue,
      'google_maps_url', s.google_maps_url,
      'format_details', s.format_details,
      'fee_details', s.fee_details,
      'contact_details', s.contact_details,
      'closes_at', s.closes_at,
      'extra_details', s.extra_details,
      'tournament_name', (select t.name from public.tournaments t where t.id = s.tournament_id),
      'is_registered', exists (
        select 1 from public.tournament_registrations r
        where r.tournament_id = s.tournament_id and auth.uid() is not null
          and (r.user_id = auth.uid() or r.player_id in (
            select p.id from public.players p where p.auth_user_id = auth.uid()
          ))
      )
    )
  end
  from (select * from public.tournament_registration_settings where id = true) s;
$function$;

create or replace function public.remove_tournament_participant(p_tournament_id uuid, p_player_id uuid)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if not (coalesce(public.is_bx_admin(), false) or coalesce(public.is_bx_content_admin(), false)) then
    raise exception using errcode = '42501', message = 'Admin or Content Admin access required.';
  end if;
  if not exists (
    select 1 from public.tournament_participants tp
    where tp.tournament_id = p_tournament_id and tp.player_id = p_player_id
  ) then
    raise exception using errcode = 'P0002', message = 'This player is not registered in the selected tournament.';
  end if;

  delete from public.tournament_registration_deck_drafts
  where tournament_id = p_tournament_id and player_id = p_player_id;
  delete from public.tournament_registrations
  where tournament_id = p_tournament_id and player_id = p_player_id;
  delete from public.tournament_participants
  where tournament_id = p_tournament_id and player_id = p_player_id;
end;
$function$;

revoke execute on function public.remove_tournament_participant(uuid, uuid) from public, anon;
grant execute on function public.remove_tournament_participant(uuid, uuid) to authenticated;
