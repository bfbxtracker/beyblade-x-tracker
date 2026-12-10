-- Admins can remove one individual tournament registration.
-- Removes the matching participant and private tournament deck draft for linked
-- Bladers, then deletes the registration row so the player can register again.
create or replace function public.admin_delete_tournament_registration(p_registration_id uuid)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
 v_registration public.tournament_registrations%rowtype;
begin
 if not (coalesce(public.is_bx_admin(),false) or coalesce(public.is_bx_content_admin(),false)) then
  raise exception using errcode='42501',message='Admin or Content Admin access required.';
 end if;

 select * into v_registration
 from public.tournament_registrations
 where id=p_registration_id
 for update;

 if not found then
  raise exception using errcode='P0002',message='This tournament registration no longer exists.';
 end if;

 if v_registration.player_id is not null then
  delete from public.tournament_registration_deck_drafts
  where tournament_id=v_registration.tournament_id
    and player_id=v_registration.player_id;

  delete from public.tournament_participants
  where tournament_id=v_registration.tournament_id
    and player_id=v_registration.player_id;
 end if;

 delete from public.tournament_registrations
 where id=v_registration.id;
end;
$function$;

revoke all on function public.admin_delete_tournament_registration(uuid) from public,anon;
grant execute on function public.admin_delete_tournament_registration(uuid) to authenticated;
