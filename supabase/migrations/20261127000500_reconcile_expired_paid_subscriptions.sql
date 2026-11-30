create or replace function public.platform_admin_expire_trials()
returns jsonb
language plpgsql
security definer
set search_path to pg_catalog, public, pg_temp
as $function$
declare
  v_expired integer;
begin
  if not public.is_platform_admin() then
    raise exception 'Platform administrator access required';
  end if;

  update public.business_subscriptions
    set status = 'expired'::public.subscription_status,
        updated_at = now()
    where status::text in ('trialing','active')
      and current_period_end is not null
      and current_period_end <= now();

  get diagnostics v_expired = row_count;
  return jsonb_build_object('expired',v_expired,'checked_at',now());
end;
$function$;