-- Safe subscription access summary for every member of a business.
-- Does not expose payment-provider identifiers or billing metadata.
create or replace function public.get_business_subscription_access(p_business_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_status text;
  v_period_end timestamptz;
  v_can_write boolean;
begin
  if auth.uid() is null or not exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id and bm.user_id = auth.uid()
  ) then
    raise exception 'No tienes acceso a este negocio.';
  end if;

  select s.status::text, s.current_period_end
    into v_status, v_period_end
  from public.business_subscriptions s
  where s.business_id = p_business_id;

  if not found then
    return jsonb_build_object('status','expired','current_period_end',null,'can_write',false);
  end if;

  v_can_write := private.business_subscription_allows_writes(p_business_id);
  if not v_can_write and v_status in ('trialing','active') then
    v_status := 'expired';
  end if;

  return jsonb_build_object(
    'status', v_status,
    'current_period_end', v_period_end,
    'can_write', v_can_write
  );
end;
$function$;

revoke all on function public.get_business_subscription_access(uuid) from public, anon;
grant execute on function public.get_business_subscription_access(uuid) to authenticated;