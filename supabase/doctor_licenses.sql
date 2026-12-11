begin;

do $$
begin
  if exists (select 1 from public.cabinet_memberships where role = 'doctor') then
    raise exception 'An existing doctor membership needs review before cutover';
  end if;
end
$$;

create schema docpocket_guard;
revoke all on schema docpocket_guard from public, anon, authenticated;
create table docpocket_guard.activation_seed (
  singleton boolean primary key check (singleton),
  seed text not null
);
alter table docpocket_guard.activation_seed enable row level security;
insert into docpocket_guard.activation_seed (singleton, seed)
values (true, pg_catalog.gen_random_uuid()::text || pg_catalog.gen_random_uuid()::text);

create function public.doctor_activation_seed() returns text
language sql stable security definer set search_path = ''
as $$
  select seed from docpocket_guard.activation_seed where singleton;
$$;

revoke all on function public.doctor_activation_seed() from public, anon, authenticated;
grant execute on function public.doctor_activation_seed() to service_role;

alter table public.cabinet_memberships add column if not exists license_valid_until timestamptz;

alter policy cabinet_membership_self on public.cabinet_memberships
  using (user_id = (select auth.uid()) and
    (role = 'secretary' or license_valid_until > now()));

create function public.bind_doctor_license(
  p_user_id uuid, p_cabinet_id text, p_name text, p_expires_at timestamptz
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_expires_at is null or p_expires_at <= now()
     or not exists (
       select 1 from auth.users
       where id = p_user_id
         and raw_app_meta_data ->> 'docpocket_cabinet' = p_cabinet_id
     ) then
    raise exception 'Invalid doctor identity or license' using errcode = '42501';
  end if;

  insert into public.cabinet_memberships (user_id, cabinet_id, role, display_name, license_valid_until)
    values (p_user_id, p_cabinet_id, 'doctor', p_name, p_expires_at)
  on conflict (user_id) do update
    set license_valid_until = greatest(cabinet_memberships.license_valid_until, excluded.license_valid_until),
        display_name = excluded.display_name
    where cabinet_memberships.role = 'doctor'
      and cabinet_memberships.cabinet_id = excluded.cabinet_id;

  if not found then raise exception 'Account already assigned to another role or cabinet'; end if;
end
$$;

revoke all on function public.bind_doctor_license(uuid, text, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.bind_doctor_license(uuid, text, text, timestamptz)
  to service_role;

create or replace function public.list_cabinet_secretaries()
returns table (user_id uuid, display_name text, email text, created_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select secretary.user_id, secretary.display_name, account.email::text, secretary.created_at
  from public.cabinet_memberships doctor
  join public.cabinet_memberships secretary on secretary.cabinet_id = doctor.cabinet_id
  join auth.users account on account.id = secretary.user_id
  where doctor.user_id = auth.uid() and doctor.role = 'doctor' and doctor.license_valid_until > now() and secretary.role = 'secretary'
  order by secretary.display_name, secretary.user_id;
$$;

create or replace function public.grant_cabinet_secretary(p_email text, p_name text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  doctor_cabinet text;
  target_id uuid;
begin
  select cabinet_id into doctor_cabinet from public.cabinet_memberships
    where user_id = auth.uid() and role = 'doctor' and license_valid_until > now()
    for share;
  if not found then
    raise exception 'Accès réservé au médecin titulaire' using errcode = '42501';
  end if;

  if p_name is null or length(btrim(p_name)) not between 1 and 120 then
    raise exception 'Nom de secrétaire invalide' using errcode = '22023';
  end if;

  select id into target_id from auth.users
    where lower(email) = lower(btrim(p_email)) and email_confirmed_at is not null;
  if not found then
    raise exception 'La secrétaire doit d’abord confirmer son compte DocPocket';
  end if;

  insert into public.cabinet_memberships(user_id, cabinet_id, role, display_name)
    values (target_id, doctor_cabinet, 'secretary', btrim(p_name))
  on conflict (user_id) do update set display_name = excluded.display_name
    where cabinet_memberships.cabinet_id = excluded.cabinet_id
      and cabinet_memberships.role = 'secretary';
  if not found then
    raise exception 'Ce compte est déjà rattaché à un cabinet ou possède le rôle médecin';
  end if;
end
$$;

create or replace function public.revoke_cabinet_secretary(p_user_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  doctor_cabinet text;
begin
  select cabinet_id into doctor_cabinet from public.cabinet_memberships
    where user_id = auth.uid() and role = 'doctor' and license_valid_until > now()
    for share;
  if not found then
    raise exception 'Accès réservé au médecin titulaire' using errcode = '42501';
  end if;
  delete from public.cabinet_memberships
    where user_id = p_user_id and cabinet_id = doctor_cabinet and role = 'secretary';
end
$$;

commit;
