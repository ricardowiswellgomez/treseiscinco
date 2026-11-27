-- Defense in depth: reject all business-scoped mutations, including SECURITY DEFINER RPCs
-- and service-role public checkout, once the subscription period has expired.

create or replace function private.enforce_business_subscription_writable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_new_business_id uuid;
  v_old_business_id uuid;
begin
  if tg_op <> 'INSERT' then
    v_old_business_id := (to_jsonb(old)->>'business_id')::uuid;
    if v_old_business_id is not null
       and not private.business_subscription_allows_writes(v_old_business_id) then
      raise exception using
        errcode = '42501',
        message = 'SUBSCRIPTION_EXPIRED: La prueba o suscripción de este negocio venció. La cuenta está en modo de solo consulta.';
    end if;
  end if;

  if tg_op <> 'DELETE' then
    v_new_business_id := (to_jsonb(new)->>'business_id')::uuid;
    if v_new_business_id is not null
       and not private.business_subscription_allows_writes(v_new_business_id) then
      raise exception using
        errcode = '42501',
        message = 'SUBSCRIPTION_EXPIRED: La prueba o suscripción de este negocio venció. La cuenta está en modo de solo consulta.';
    end if;
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$function$;

revoke all on function private.enforce_business_subscription_writable() from public, anon, authenticated;

do $block$
declare
  r record;
begin
  for r in
    select c.relname as table_name
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind = 'r'
      and exists (
        select 1 from information_schema.columns col
        where col.table_schema = 'public'
          and col.table_name = c.relname
          and col.column_name = 'business_id'
      )
      and c.relname not in (
        'business_subscriptions',
        'platform_subscription_events',
        'platform_subscription_payments',
        'public_checkout_rate_limits',
        'business_payment_integrations'
      )
  loop
    execute format('drop trigger if exists enforce_subscription_write on public.%I', r.table_name);
    execute format(
      'create trigger enforce_subscription_write before insert or update or delete on public.%I for each row execute function private.enforce_business_subscription_writable()',
      r.table_name
    );
  end loop;
end;
$block$;

create or replace function private.enforce_business_row_writable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if tg_op <> 'INSERT' and not private.business_subscription_allows_writes(old.id) then
    raise exception using
      errcode = '42501',
      message = 'SUBSCRIPTION_EXPIRED: La prueba o suscripción de este negocio venció. La cuenta está en modo de solo consulta.';
  end if;
  if tg_op = 'UPDATE' and not private.business_subscription_allows_writes(new.id) then
    raise exception using
      errcode = '42501',
      message = 'SUBSCRIPTION_EXPIRED: La prueba o suscripción de este negocio venció. La cuenta está en modo de solo consulta.';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$function$;

revoke all on function private.enforce_business_row_writable() from public, anon, authenticated;

drop trigger if exists enforce_subscription_write on public.businesses;
create trigger enforce_subscription_write
before update or delete on public.businesses
for each row execute function private.enforce_business_row_writable();