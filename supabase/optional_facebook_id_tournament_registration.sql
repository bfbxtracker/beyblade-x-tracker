-- Adds an optional Facebook ID to every tournament registration.
alter table public.tournament_registrations
  add column if not exists facebook_id text;

-- Replace the registration RPC with a version that stores the optional field.
drop function if exists public.submit_tournament_registration(text,text,jsonb,text);
create function public.submit_tournament_registration(
  p_blader_name text default null,
  p_real_name text default null,
  p_deck jsonb default '[]'::jsonb,
  p_bkash_trx_id text default null,
  p_facebook_id text default null
) returns uuid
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
  v_bkash_trx_id text := nullif(btrim(p_bkash_trx_id),'');
  v_facebook_id text := nullif(btrim(p_facebook_id),'');
begin
  if v_bkash_trx_id is null or v_bkash_trx_id !~ '^[A-Za-z0-9]{10,11}$' then
    raise exception using errcode='22023',message='Enter your bKash TrxID using 10 or 11 letters and numbers.';
  end if;
  if v_facebook_id is not null and length(v_facebook_id)>255 then
    raise exception using errcode='22023',message='Facebook ID must be 255 characters or fewer.';
  end if;

  select * into v_settings from public.tournament_registration_settings where id=true;
  if not found or not v_settings.is_open or v_settings.tournament_id is null
     or (v_settings.closes_at is not null and v_settings.closes_at <= now()) then
    raise exception using errcode='P0001',message='Tournament registration is currently closed.';
  end if;

  if v_user_id is not null then
    v_is_verified := coalesce(public.is_bx_approved_viewer(),false)
      or coalesce(public.is_bx_admin(),false);
  end if;

  if v_is_verified then
    select * into v_player from public.players where auth_user_id=v_user_id;
    if not found then
      raise exception using errcode='42501',message='Your approved account is not linked to a Blader profile.';
    end if;
    if exists(select 1 from public.tournament_registrations r where r.tournament_id=v_settings.tournament_id and r.player_id=v_player.id) then
      raise exception using errcode='23505',message='This Blader is already registered for this tournament.';
    end if;
    v_blader_name := coalesce(nullif(btrim(p_blader_name),''),v_player.name);
    if v_blader_name <> v_player.name then
      raise exception using errcode='42501',message='You can only register using your linked Blader profile.';
    end if;
    v_real_name := coalesce(nullif(btrim(v_player.viewer_name),''),nullif(btrim(p_real_name),''),v_player.name);
    if jsonb_typeof(coalesce(p_deck,'[]'::jsonb)) <> 'array' then
      raise exception using errcode='22023',message='Deck selection is invalid.';
    end if;
    if jsonb_array_length(coalesce(p_deck,'[]'::jsonb)) > 0 then
      select d.deck into v_deck from public.tournament_registration_deck_drafts d
      where d.user_id=v_user_id and d.player_id=v_player.id and d.tournament_id=v_settings.tournament_id;
      if not found then
        raise exception using errcode='22023',message='Save your tournament deck before submitting registration.';
      end if;
    else
      v_deck := '[]'::jsonb;
    end if;
    insert into public.tournament_registrations(tournament_id,player_id,user_id,blader_name,real_name,registration_type,deck,bkash_trx_id,facebook_id)
    values(v_settings.tournament_id,v_player.id,v_user_id,v_player.name,v_real_name,'verified',v_deck,v_bkash_trx_id,v_facebook_id)
    returning id into v_registration_id;
    insert into public.tournament_participants(tournament_id,player_id,deck)
    values(v_settings.tournament_id,v_player.id,'[]'::jsonb)
    on conflict(tournament_id,player_id) do nothing;
  else
    v_real_name := nullif(btrim(p_real_name),'');
    if v_real_name is null or length(v_real_name)>100 then
      raise exception using errcode='22023',message='Your real name is required (maximum 100 characters).';
    end if;
    if v_user_id is not null and exists(select 1 from public.tournament_registrations r where r.tournament_id=v_settings.tournament_id and r.player_id is null and r.user_id=v_user_id) then
      raise exception using errcode='23505',message='You have already registered for this tournament.';
    end if;
    if v_user_id is null and exists(select 1 from public.tournament_registrations r where r.tournament_id=v_settings.tournament_id and r.player_id is null and r.user_id is null and lower(btrim(r.real_name))=lower(v_real_name)) then
      raise exception using errcode='23505',message='This name is already registered for this tournament.';
    end if;
    v_blader_name := v_real_name;
    insert into public.tournament_registrations(tournament_id,user_id,blader_name,real_name,registration_type,deck,bkash_trx_id,facebook_id)
    values(v_settings.tournament_id,v_user_id,v_blader_name,v_real_name,'guest','[]'::jsonb,v_bkash_trx_id,v_facebook_id)
    returning id into v_registration_id;
  end if;
  return v_registration_id;
exception
  when unique_violation then
    raise exception using errcode='23505',message='This player has already registered for this tournament.';
end;
$function$;
grant execute on function public.submit_tournament_registration(text,text,jsonb,text,text) to public, anon, authenticated, service_role;

-- Expose Facebook ID in the admin-only registration records view.
drop function if exists public.admin_list_tournament_registrations(uuid);
create function public.admin_list_tournament_registrations(p_tournament_id uuid)
returns table(
  id uuid,tournament_id uuid,player_id uuid,user_id uuid,blader_name text,real_name text,
  registration_type text,deck jsonb,bkash_trx_id text,facebook_id text,created_at timestamptz
)
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
 if not (coalesce(public.is_bx_admin(),false) or coalesce(public.is_bx_content_admin(),false)) then
  raise exception using errcode='42501',message='Administrator or content administrator access required.';
 end if;
 return query
 select r.id,r.tournament_id,r.player_id,r.user_id,r.blader_name,r.real_name,r.registration_type,
   case when coalesce(s.is_open and (s.closes_at is null or s.closes_at>now()),false)
        then '[]'::jsonb else r.deck end,
   r.bkash_trx_id,r.facebook_id,r.created_at
 from public.tournament_registrations r
 left join public.tournament_registration_settings s
   on s.id=true and s.tournament_id=r.tournament_id
 where r.tournament_id=p_tournament_id
 order by r.created_at desc;
end;
$function$;
grant execute on function public.admin_list_tournament_registrations(uuid) to public, anon, authenticated, service_role;