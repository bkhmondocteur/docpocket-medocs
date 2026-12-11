-- Apply after containment.sql. Existing stock and legacy delegation rows are kept.
begin;

create table public.cabinet_memberships (
  user_id uuid primary key references auth.users(id) on delete cascade,
  cabinet_id text not null check (cabinet_id ~ '^CAB-[A-Za-z0-9_-]+$'),
  role text not null check (role in ('doctor', 'secretary')),
  display_name text not null check (btrim(display_name) <> ''),
  created_at timestamptz not null default now()
);

create unique index cabinet_memberships_one_doctor
  on public.cabinet_memberships(cabinet_id) where role = 'doctor';

alter table public.cabinet_memberships enable row level security;
revoke all on public.cabinet_memberships from public, anon, authenticated;
grant select on public.cabinet_memberships to authenticated;

create policy cabinet_membership_self
  on public.cabinet_memberships for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "Acces stock cabinet" on public.cabinet_stock;
drop policy if exists "Acces stock cabinet anonyme" on public.cabinet_stock;
drop policy if exists "Acces delegations cabinet" on public.cabinet_delegations;
drop policy if exists "Acces delegations cabinet anonyme" on public.cabinet_delegations;

-- An unexpected permissive policy must be reviewed instead of silently kept.
do $$
begin
  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename in ('cabinet_stock', 'cabinet_delegations')
  ) then
    raise exception 'Review remaining policies before enabling cabinet access';
  end if;
end
$$;

alter table public.cabinet_stock enable row level security;
alter table public.cabinet_delegations enable row level security;
revoke all on public.cabinet_stock, public.cabinet_delegations
  from public, anon, authenticated;
grant select, insert, update on public.cabinet_stock to authenticated;

create policy cabinet_stock_read
  on public.cabinet_stock for select to authenticated
  using (cabinet_id in (select cabinet_id from public.cabinet_memberships));

create policy cabinet_stock_insert
  on public.cabinet_stock for insert to authenticated
  with check (cabinet_id in (select cabinet_id from public.cabinet_memberships));

create policy cabinet_stock_update
  on public.cabinet_stock for update to authenticated
  using (cabinet_id in (select cabinet_id from public.cabinet_memberships))
  with check (cabinet_id in (select cabinet_id from public.cabinet_memberships));

create function public.list_cabinet_secretaries()
returns table (user_id uuid, display_name text, email text, created_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select secretary.user_id, secretary.display_name, account.email::text, secretary.created_at
  from public.cabinet_memberships doctor
  join public.cabinet_memberships secretary on secretary.cabinet_id = doctor.cabinet_id
  join auth.users account on account.id = secretary.user_id
  where doctor.user_id = auth.uid() and doctor.role = 'doctor' and secretary.role = 'secretary'
  order by secretary.display_name, secretary.user_id;
$$;

create function public.grant_cabinet_secretary(p_email text, p_name text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  doctor_cabinet text;
  target_id uuid;
begin
  select cabinet_id into doctor_cabinet from public.cabinet_memberships
    where user_id = auth.uid() and role = 'doctor'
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

create function public.revoke_cabinet_secretary(p_user_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  doctor_cabinet text;
begin
  select cabinet_id into doctor_cabinet from public.cabinet_memberships
    where user_id = auth.uid() and role = 'doctor'
    for share;
  if not found then
    raise exception 'Accès réservé au médecin titulaire' using errcode = '42501';
  end if;
  delete from public.cabinet_memberships
    where user_id = p_user_id and cabinet_id = doctor_cabinet and role = 'secretary';
end
$$;

revoke all on function public.list_cabinet_secretaries(),
  public.grant_cabinet_secretary(text, text), public.revoke_cabinet_secretary(uuid)
  from public, anon, authenticated;
grant execute on function public.list_cabinet_secretaries(),
  public.grant_cabinet_secretary(text, text), public.revoke_cabinet_secretary(uuid)
  to authenticated;

-- A privileged administrator enrolls each confirmed physician after verifying
-- ownership of the corresponding cabinet. Users cannot enroll themselves as a doctor.
commit;
