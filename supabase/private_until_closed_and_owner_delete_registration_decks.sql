-- Keep tournament registration decks private until registration closes.
-- Admins are not allowed to read another player's draft before closure.
drop policy if exists "Owners and admins can read registration deck drafts"
  on public.tournament_registration_deck_drafts;
create policy "Owners can read their own registration deck drafts"
  on public.tournament_registration_deck_drafts
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Optional Ratchets; Blades and Bits required, with no duplicate selected parts.
create or replace function public.guard_tournament_registration_deck_draft()
returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_open boolean;
begin
 if tg_op='UPDATE' and old.locked_at is not null then
   raise exception using errcode='42501',message='This tournament deck is locked because registration has closed.';
 end if;
 if new.locked_at is not null then
   raise exception using errcode='42501',message='This tournament deck is locked because registration has closed.';
 end if;
 if auth.uid() is null or new.user_id is distinct from auth.uid() then
   raise exception using errcode='42501',message='Only the linked Blader profile owner can save this tournament deck.';
 end if;
 if not (coalesce(public.is_bx_approved_viewer(),false) or coalesce(public.is_bx_admin(),false)) then
   raise exception using errcode='42501',message='An approved viewer account is required.';
 end if;
 if not exists(select 1 from public.players p where p.id=new.player_id and p.auth_user_id=auth.uid()) then
   raise exception using errcode='42501',message='This Blader profile is not linked to your account.';
 end if;
 select coalesce(s.is_open and (s.closes_at is null or s.closes_at>now()),false)
 into v_open from public.tournament_registration_settings s
 where s.id=true and s.tournament_id=new.tournament_id;
 if not coalesce(v_open,false) then
   raise exception using errcode='42501',message='Tournament registration is closed. This deck can no longer be changed.';
 end if;
 if jsonb_typeof(new.deck)<>'array' or jsonb_array_length(new.deck)<>3
   or exists(select 1 from jsonb_array_elements(new.deck) x
     where nullif(btrim(x->>'blade'),'') is null or nullif(btrim(x->>'bit'),'') is null) then
   raise exception using errcode='22023',message='Choose a Blade and Bit for all three combos. Ratchets are optional.';
 end if;
 if (select count(distinct lower(x->>'blade')) from jsonb_array_elements(new.deck) x)<>3
   or (select count(distinct lower(x->>'bit')) from jsonb_array_elements(new.deck) x)<>3
   or (select count(distinct lower(x->>'ratchet')) from jsonb_array_elements(new.deck) x
       where nullif(btrim(x->>'ratchet'),'') is not null)
      <> (select count(*) from jsonb_array_elements(new.deck) x
          where nullif(btrim(x->>'ratchet'),'') is not null) then
   raise exception using errcode='22023',message='A deck cannot contain duplicate Blades, Ratchets or Bits.';
 end if;
 new.updated_at:=now();
 update public.tournament_registrations set deck=new.deck
 where player_id=new.player_id and tournament_id=new.tournament_id and registration_type='verified';
 return new;
end;
$function$;

-- Only approved viewers/admins can see decks belonging to other Bladers,
-- and only after that tournament's registration has closed.
create or replace function public.get_public_tournament_registration_decks(p_player_id uuid)
returns jsonb language sql stable security definer set search_path to ''
as $function$
 select case when auth.uid() is null or not coalesce(public.can_view_bx_details(),false)
 then '[]'::jsonb else coalesce((
  select jsonb_agg(jsonb_build_object(
   'tournament_id',d.tournament_id,'tournament_name',t.name,'player_id',d.player_id,
   'deck',d.deck,'is_open',false,
   'is_registered',exists(select 1 from public.tournament_registrations r
     where r.player_id=d.player_id and r.tournament_id=d.tournament_id and r.registration_type='verified')
  ) order by d.updated_at desc)
  from public.tournament_registration_deck_drafts d
  join public.tournaments t on t.id=d.tournament_id
  where d.player_id=p_player_id and (
   d.locked_at is not null or exists(
    select 1 from public.tournament_registration_settings s
    where s.id=true and s.tournament_id=d.tournament_id
      and (not s.is_open or (s.closes_at is not null and s.closes_at<=now()))
   )
  )
 ),'[]'::jsonb) end;
$function$;
revoke all on function public.get_public_tournament_registration_decks(uuid) from public,anon;
grant execute on function public.get_public_tournament_registration_decks(uuid) to authenticated;

-- Owners can delete their own tournament deck at any time; registration remains.
create or replace function public.delete_my_tournament_registration_deck(p_tournament_id uuid)
returns void language plpgsql security definer set search_path to ''
as $function$
declare v_player_id uuid;
begin
 if auth.uid() is null then
  raise exception using errcode='42501',message='Sign in to manage your tournament deck.';
 end if;
 select p.id into v_player_id from public.players p
 where p.auth_user_id=auth.uid() limit 1;
 if v_player_id is null then
  raise exception using errcode='42501',message='Your account is not linked to a Blader profile.';
 end if;
 delete from public.tournament_registration_deck_drafts d
 where d.tournament_id=p_tournament_id and d.player_id=v_player_id and d.user_id=auth.uid();
 update public.tournament_registrations set deck='[]'::jsonb
 where tournament_id=p_tournament_id and player_id=v_player_id and registration_type='verified';
end;
$function$;
revoke all on function public.delete_my_tournament_registration_deck(uuid) from public,anon;
grant execute on function public.delete_my_tournament_registration_deck(uuid) to authenticated;
