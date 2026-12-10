-- Prevent admin registration-record RPC from exposing tournament decks before close.
create or replace function public.admin_list_tournament_registrations(p_tournament_id uuid)
returns table(
 id uuid,tournament_id uuid,player_id uuid,user_id uuid,blader_name text,real_name text,
 registration_type text,deck jsonb,bkash_trx_id text,created_at timestamptz
)
language plpgsql stable security definer set search_path to ''
as $function$
begin
 if not (coalesce(public.is_bx_admin(),false) or coalesce(public.is_bx_content_admin(),false)) then
  raise exception using errcode='42501',message='Administrator or content administrator access required.';
 end if;
 return query
 select r.id,r.tournament_id,r.player_id,r.user_id,r.blader_name,r.real_name,r.registration_type,
   case when coalesce(s.is_open and (s.closes_at is null or s.closes_at>now()),false)
        then '[]'::jsonb else r.deck end,
   r.bkash_trx_id,r.created_at
 from public.tournament_registrations r
 left join public.tournament_registration_settings s on s.id=true and s.tournament_id=r.tournament_id
 where r.tournament_id=p_tournament_id
 order by r.created_at desc;
end;
$function$;
