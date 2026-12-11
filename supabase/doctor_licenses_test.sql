begin;

insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data)
values ('e2000000-0000-4000-8000-000000000001', 'doctor-license@example.invalid', now(),
        '{"docpocket_cabinet":"CAB-SIGNED-TEST"}');

insert into public.cabinet_stock (cabinet_id, stock_json)
values ('CAB-SIGNED-TEST', '{"medicines":[],"movements":[]}'),
       ('CAB-OTHER-TEST', '{"medicines":[],"movements":[]}');

do $$ begin
  if has_function_privilege('anon', 'public.bind_doctor_license(uuid,text,text,timestamptz)', 'EXECUTE')
    or has_function_privilege('authenticated', 'public.bind_doctor_license(uuid,text,text,timestamptz)', 'EXECUTE')
    or has_function_privilege('authenticated', 'public.doctor_activation_seed()', 'EXECUTE')
    or has_function_privilege('anon', 'public.doctor_activation_seed()', 'EXECUTE') then
    raise exception 'A client could bind its own license';
  end if;
end $$;

set local role service_role;
select public.bind_doctor_license(
  'e2000000-0000-4000-8000-000000000001', 'CAB-SIGNED-TEST', 'Médecin test', now() + interval '1 day'
);
do $$ begin
  begin
    perform public.bind_doctor_license(
      'e2000000-0000-4000-8000-000000000001', 'CAB-OTHER-TEST', 'Médecin test', now() + interval '1 day'
    );
    raise exception 'Binding unexpected cabinet succeeded';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','e2000000-0000-4000-8000-000000000001',true);
do $$ begin
  if (select array_agg(cabinet_id) from public.cabinet_stock) is distinct from array['CAB-SIGNED-TEST'] then
    raise exception 'An authenticated license did not see exactly its own stock';
  end if;
end $$;

reset role;
update public.cabinet_memberships set license_valid_until = now() - interval '1 second'
  where user_id = 'e2000000-0000-4000-8000-000000000001';

set local role authenticated;
do $$ begin
  if exists (select 1 from public.cabinet_stock) then
    raise exception 'An expired license still has access to stock';
  end if;
end $$;

rollback;
