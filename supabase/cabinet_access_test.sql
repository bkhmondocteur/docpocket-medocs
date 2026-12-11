-- Run after cabinet_access.sql. Test rows and account grants are always rolled back.
begin;

insert into auth.users (id, email, email_confirmed_at)
values ('e1000000-0000-4000-8000-000000000001', 'doctor-a-isolation@example.invalid', now()),
       ('e1000000-0000-4000-8000-000000000002', 'doctor-b-isolation@example.invalid', now()),
       ('e1000000-0000-4000-8000-000000000003', 'secretary-isolation@example.invalid', now());

insert into public.cabinet_memberships (user_id, cabinet_id, role, display_name)
values ('e1000000-0000-4000-8000-000000000001', 'CAB-RLS_TEST_A', 'doctor', 'Médecin A'),
       ('e1000000-0000-4000-8000-000000000002', 'CAB-RLS_TEST_B', 'doctor', 'Médecin B');

insert into public.cabinet_stock (cabinet_id, stock_json)
values ('CAB-RLS_TEST_A', '{"medicines":[],"movements":[]}'),
       ('CAB-RLS_TEST_B', '{"medicines":[],"movements":[]}');

do $$
begin
  if has_table_privilege('anon', 'public.cabinet_stock', 'SELECT,INSERT,UPDATE,DELETE')
      or has_table_privilege('anon', 'public.cabinet_delegations', 'SELECT,INSERT,UPDATE,DELETE')
      or has_function_privilege('anon', 'public.list_cabinet_secretaries()', 'EXECUTE') then
    raise exception 'Anonymous stock or delegation access is still present';
  end if;
end
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000001', true);

do $$
declare affected integer;
begin
  if (select array_agg(cabinet_id) from public.cabinet_stock) is distinct from array['CAB-RLS_TEST_A'] then
    raise exception 'Doctor A did not receive exactly their own stock';
  end if;
  update public.cabinet_stock set stock_json = '{}' where cabinet_id = 'CAB-RLS_TEST_B';
  get diagnostics affected = row_count;
  if affected <> 0 then raise exception 'Doctor A modified the stock of doctor B'; end if;
  begin
    insert into public.cabinet_stock(cabinet_id, stock_json) values ('CAB-RLS_OTHER', '{}');
    raise exception 'Doctor A created a stock for another cabinet';
  exception when insufficient_privilege then null;
  end;
end
$$;

select public.grant_cabinet_secretary('secretary-isolation@example.invalid', 'Secrétaire A');
select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000003', true);

do $$
begin
  if (select array_agg(cabinet_id) from public.cabinet_stock) is distinct from array['CAB-RLS_TEST_A'] then
    raise exception 'Secretary did not receive exactly the delegated stock';
  end if;
  begin
    perform public.grant_cabinet_secretary('doctor-b-isolation@example.invalid', 'Interdit');
    raise exception 'Secretary granted access';
  exception when insufficient_privilege then null;
  end;
end
$$;

select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000002', true);
select public.revoke_cabinet_secretary('e1000000-0000-4000-8000-000000000003');

do $$
begin
  if (select array_agg(cabinet_id) from public.cabinet_stock) is distinct from array['CAB-RLS_TEST_B'] then
    raise exception 'Doctor B did not receive exactly their own stock';
  end if;
end
$$;

select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000003', true);
do $$
begin
  if not exists (select 1 from public.cabinet_stock where cabinet_id = 'CAB-RLS_TEST_A') then
    raise exception 'Doctor B revoked a secretary belonging to doctor A';
  end if;
end
$$;

select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000001', true);
select public.revoke_cabinet_secretary('e1000000-0000-4000-8000-000000000003');
select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000003', true);
do $$
begin
  if exists (select 1 from public.cabinet_stock) then
    raise exception 'Revoked secretary retained stock access';
  end if;
end
$$;

rollback;
select 'Cabinet isolation and revocation verified' as result;
