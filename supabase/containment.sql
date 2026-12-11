-- Block the legacy REST clients while preserving all stock and delegation rows.
begin;

revoke all privileges on table public.cabinet_stock, public.cabinet_delegations
  from public, anon, authenticated;

-- Verify effective permissions before committing, including inherited grants.
do $$
declare
  api_role text;
  target_table regclass;
  operation text;
begin
  foreach api_role in array array['anon', 'authenticated'] loop
    foreach target_table in array array['public.cabinet_stock'::regclass, 'public.cabinet_delegations'::regclass] loop
      foreach operation in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] loop
        if has_table_privilege(api_role, target_table, operation) then
          raise exception 'Privilege % remains for % on %', operation, api_role, target_table;
        end if;
      end loop;
      foreach operation in array array['SELECT', 'INSERT', 'UPDATE', 'REFERENCES'] loop
        if has_any_column_privilege(api_role, target_table, operation) then
          raise exception 'Column privilege % remains for % on %', operation, api_role, target_table;
        end if;
      end loop;
    end loop;
  end loop;
end
$$;

commit;

select 'cabinet_stock' as table_name, count(*) as rows_preserved
from public.cabinet_stock
union all
select 'cabinet_delegations', count(*)
from public.cabinet_delegations;
