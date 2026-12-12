begin;

grant select on public.cabinet_memberships to service_role;

create table docpocket_guard.secretary_keys (
  key_hash text primary key check (key_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null unique references public.cabinet_memberships(user_id) on delete cascade
);
alter table docpocket_guard.secretary_keys enable row level security;

create function public.bind_secretary_key(
  p_doctor_id uuid, p_user_id uuid, p_name text, p_key_hash text
) returns text
language plpgsql security definer set search_path = ''
as $$
declare
  doctor_cabinet text;
begin
  select cabinet_id into doctor_cabinet from public.cabinet_memberships
    where user_id = p_doctor_id and role = 'doctor' and license_valid_until > now()
    for share;
  if not found then
    raise exception 'Accès réservé au médecin titulaire' using errcode = '42501';
  end if;

  if p_name is null or length(btrim(p_name)) not between 1 and 120 then
    raise exception 'Nom de secrétaire invalide' using errcode = '22023';
  end if;

  if not exists (select 1 from auth.users where id = p_user_id
    and raw_app_meta_data ->> 'docpocket_secretary_key' = 'true') then
    raise exception 'Compte secrétaire invalide' using errcode = '42501';
  end if;

  insert into public.cabinet_memberships(user_id, cabinet_id, role, display_name)
    values (p_user_id, doctor_cabinet, 'secretary', btrim(p_name));
  insert into docpocket_guard.secretary_keys(key_hash, user_id) values (p_key_hash, p_user_id);
  return doctor_cabinet;
end
$$;

create function public.resolve_secretary_key(p_key_hash text)
returns table (user_id uuid, cabinet_id text, email text)
language sql stable security definer set search_path = ''
as $$
  select membership.user_id, membership.cabinet_id, account.email::text
  from docpocket_guard.secretary_keys secret
  join public.cabinet_memberships membership using (user_id)
  join auth.users account on account.id = membership.user_id
  where secret.key_hash = p_key_hash and membership.role = 'secretary'
    and account.raw_app_meta_data ->> 'docpocket_secretary_key' = 'true';
$$;

revoke all on function public.bind_secretary_key(uuid, uuid, text, text),
  public.resolve_secretary_key(text) from public, anon, authenticated;
grant execute on function public.bind_secretary_key(uuid, uuid, text, text),
  public.resolve_secretary_key(text) to service_role;

create or replace function public.list_cabinet_secretaries()
returns table (user_id uuid, display_name text, email text, created_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select secretary.user_id, secretary.display_name,
    case when account.raw_app_meta_data ->> 'docpocket_secretary_key' = 'true'
      then null else account.email::text end, secretary.created_at
  from public.cabinet_memberships doctor
  join public.cabinet_memberships secretary on secretary.cabinet_id = doctor.cabinet_id
  join auth.users account on account.id = secretary.user_id
  where doctor.user_id = auth.uid() and doctor.role = 'doctor'
    and doctor.license_valid_until > now() and secretary.role = 'secretary'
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
    where lower(email) = lower(btrim(p_email)) and email_confirmed_at is not null
      and raw_app_meta_data ->> 'docpocket_secretary_key' is distinct from 'true';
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

commit;
