-- Tournament decks are intentionally public after their registration closes.
-- The function returns no draft data while that tournament is still the active
-- open registration, and can be called by public profile visitors.
create or replace function public.get_public_tournament_registration_decks(p_player_id uuid)
returns jsonb language sql stable security definer set search_path to ''
as $function$
 select coalesce((
  select jsonb_agg(jsonb_build_object(
   'tournament_id',d.tournament_id,'tournament_name',t.name,'player_id',d.player_id,
   'deck',d.deck,'is_open',false,
   'is_registered',exists(select 1 from public.tournament_registrations r
    where r.player_id=d.player_id and r.tournament_id=d.tournament_id and r.registration_type='verified')
  ) order by d.updated_at desc)
  from public.tournament_registration_deck_drafts d
  join public.tournaments t on t.id=d.tournament_id
  where d.player_id=p_player_id and (
   d.locked_at is not null or not exists(
    select 1 from public.tournament_registration_settings s
    where s.id=true and s.tournament_id=d.tournament_id
      and s.is_open and (s.closes_at is null or s.closes_at>now())
   )
  )
 ),'[]'::jsonb);
$function$;
revoke all on function public.get_public_tournament_registration_decks(uuid) from public;
grant execute on function public.get_public_tournament_registration_decks(uuid) to anon,authenticated;
