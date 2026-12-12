begin;

insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data)
values
  ('e3000000-0000-4000-8000-000000000001', 'key-doctor-a@example.invalid', now(), '{}'),
  ('e3000000-0000-4000-8000-000000000002', 'key-doctor-b@example.invalid', now(), '{}'),
  ('e3000000-0000-4000-8000-000000000003', 'key-secretary@example.invalid', now(),
   '{"docpocket_secretary_key":true}');

insert into public.cabinet_memberships (user_id, cabinet_id, role, display_name, license_valid_until)
values
  ('e3000000-0000-4000-8000-000000000001', 'CAB-KEY-TEST-A', 'doctor', 'Médecin A', now() + interval '1 day'),
  ('e3000000-0000-4000-8000-000000000002', 'CAB-KEY-TEST-B', 'doctor', 'Médecin B', now() + interval '1 day');

insert into public.cabinet_stock (cabinet_id, stock_json)
values ('CAB-KEY-TEST-A', '{"medicines":[],"movements":[]}'),
       ('CAB-KEY-TEST-B', '{"medicines":[],"movements":[]}');

do $$ begin
  if exists (
    select 1 from (values ('anon'), ('authenticated')) as clients(role)
    where has_function_privilege(role, 'public.bind_secretary_key(uuid,uuid,text,text)', 'EXECUTE')
       or has_function_privilege(role, 'public.resolve_secretary_key(text)', 'EXECUTE')
       or has_schema_privilege(role, 'docpocket_guard', 'USAGE')
  ) then raise exception 'A client can access private key issuance or lookup'; end if;
end $$;

set local role service_role;
do $$ begin
  if public.bind_secretary_key('e3000000-0000-4000-8000-000000000001',
      'e3000000-0000-4000-8000-000000000003', 'Secrétaire A', repeat('a', 64))
      is distinct from 'CAB-KEY-TEST-A' then
    raise exception 'The key was assigned to the wrong cabinet';
  end if;
  if (select cabinet_id from public.resolve_secretary_key(repeat('a', 64)))
      is distinct from 'CAB-KEY-TEST-A' then raise exception 'The active key could not be resolved'; end if;
  if exists (select 1 from public.resolve_secretary_key(repeat('b', 64))) then
    raise exception 'An unissued key was accepted';
  end if;
  begin
    perform public.bind_secretary_key('e3000000-0000-4000-8000-000000000003',
      'e3000000-0000-4000-8000-000000000003', 'Secrétaire A', repeat('b', 64));
    raise exception 'A secretary could issue a key';
  exception when insufficient_privilege then null;
  end;
end $$;

reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub', 'e3000000-0000-4000-8000-000000000002', true);
select public.revoke_cabinet_secretary('e3000000-0000-4000-8000-000000000003');
do $$ begin
  if exists (select 1 from public.list_cabinet_secretaries()) then
    raise exception 'A doctor can see another cabinet secretary';
  end if;
end $$;

select set_config('request.jwt.claim.sub', 'e3000000-0000-4000-8000-000000000003', true);
do $$ begin
  if (select array_agg(cabinet_id) from public.cabinet_stock) is distinct from array['CAB-KEY-TEST-A'] then
    raise exception 'The secretary could not access exactly the assigned cabinet';
  end if;
  begin
    insert into public.cabinet_stock (cabinet_id, stock_json) values ('CAB-KEY-TEST-C', '{}');
    raise exception 'The secretary wrote to another cabinet';
  exception when insufficient_privilege then null;
  end;
end $$;

select set_config('request.jwt.claim.sub', 'e3000000-0000-4000-8000-000000000001', true);
select public.revoke_cabinet_secretary('e3000000-0000-4000-8000-000000000003');
select set_config('request.jwt.claim.sub', 'e3000000-0000-4000-8000-000000000003', true);
do $$ begin
  if exists (select 1 from public.cabinet_stock) then
    raise exception 'A revoked session still had access to stock';
  end if;
end $$;

reset role;
set local role service_role;
do $$ begin
  if exists (select 1 from public.resolve_secretary_key(repeat('a', 64))) then
    raise exception 'A revoked key can still be used to connect';
  end if;
end $$;

rollback;
