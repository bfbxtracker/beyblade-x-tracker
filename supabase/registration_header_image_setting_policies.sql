-- Public pages and social previews can read the registration header image URL.
-- Only users allowed by can_manage_bx_content() can change this setting.
drop policy if exists "Anyone can read registration header image" on public.bx_app_settings;
create policy "Anyone can read registration header image"
on public.bx_app_settings for select
to anon, authenticated
using (setting_key = 'registration_header_image');

drop policy if exists "Admins manage registration header image" on public.bx_app_settings;
create policy "Admins manage registration header image"
on public.bx_app_settings for all
to authenticated
using (setting_key = 'registration_header_image' and public.can_manage_bx_content())
with check (setting_key = 'registration_header_image' and public.can_manage_bx_content());
