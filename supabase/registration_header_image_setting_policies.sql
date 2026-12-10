-- Allow public registration pages to read the header image URL while keeping
-- all writes restricted to users allowed by can_manage_bx_content().
-- Consolidate the existing deck-image policies to avoid overlapping policies.
drop policy if exists "Anyone can read deck image visibility" on public.bx_app_settings;
drop policy if exists "Anyone can read registration header image" on public.bx_app_settings;
create policy "Anyone can read public app settings"
on public.bx_app_settings for select
to anon, authenticated
using (setting_key in ('deck_images_visible','registration_header_image'));

drop policy if exists "Admins manage deck image visibility" on public.bx_app_settings;
drop policy if exists "Admins manage registration header image" on public.bx_app_settings;
create policy "Admins manage public app settings"
on public.bx_app_settings for all
to authenticated
using (setting_key in ('deck_images_visible','registration_header_image') and public.can_manage_bx_content())
with check (setting_key in ('deck_images_visible','registration_header_image') and public.can_manage_bx_content());
