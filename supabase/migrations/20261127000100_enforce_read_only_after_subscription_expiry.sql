-- Enforce read-only access when a business trial or paid period has expired.
-- Read policies remain available; every business write path must check the current period.

create or replace function private.business_subscription_allows_writes(p_business_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.business_subscriptions s
    where s.business_id = p_business_id
      and s.status::text in ('trialing', 'active')
      and s.current_period_end is not null
      and s.current_period_end > now()
  );
$function$;

revoke all on function private.business_subscription_allows_writes(uuid) from public, anon, authenticated;

create or replace function private.can_access_business(p_business_id uuid, p_permission text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.business_members bm
    where bm.business_id = p_business_id
      and bm.user_id = (select auth.uid())
      and (
        bm.role in ('owner'::public.business_member_role, 'admin'::public.business_member_role)
        or p_permission is null
        or coalesce((bm.permissions ->> p_permission)::boolean, false)
      )
      and (
        p_permission is null
        or right(p_permission, 5) = '_view'
        or private.business_subscription_allows_writes(p_business_id)
      )
  );
$function$;

-- Managers may continue reading their subscription details and records after expiry.
-- The following policies add the billing gate only to operations that mutate data.

drop policy if exists businesses_update_owner_only on public.businesses;
create policy businesses_update_owner_only on public.businesses
for update to authenticated
using (
  owner_user_id = (select auth.uid())
  and private.business_subscription_allows_writes(id)
)
with check (
  owner_user_id = (select auth.uid())
  and private.business_subscription_allows_writes(id)
);

-- An expired owner/member cannot create a second business to obtain another free trial.
drop policy if exists businesses_insert_owner on public.businesses;
create policy businesses_insert_owner on public.businesses
for insert to authenticated
with check (
  owner_user_id = (select auth.uid())
  and not exists (
    select 1
    from public.businesses existing
    where (
      existing.owner_user_id = (select auth.uid())
      or exists (
        select 1
        from public.business_members bm
        where bm.business_id = existing.id
          and bm.user_id = (select auth.uid())
      )
    )
    and not private.business_subscription_allows_writes(existing.id)
  )
);

drop policy if exists bank_accounts_insert_managers on public.bank_accounts;
create policy bank_accounts_insert_managers on public.bank_accounts
for insert to authenticated
with check (
  private.can_manage_members(business_id)
  and private.business_subscription_allows_writes(business_id)
  and created_by = (select auth.uid())
  and opening_balance_date <= ((now() at time zone 'America/Bogota'))::date
  and currency_code = (
    select b.currency_code from public.businesses b where b.id = bank_accounts.business_id
  )
);

drop policy if exists bank_accounts_update_managers on public.bank_accounts;
create policy bank_accounts_update_managers on public.bank_accounts
for update to authenticated
using (
  private.can_manage_members(business_id)
  and private.business_subscription_allows_writes(business_id)
)
with check (
  private.can_manage_members(business_id)
  and private.business_subscription_allows_writes(business_id)
);

drop policy if exists bank_movements_insert_manual on public.bank_movements;
create policy bank_movements_insert_manual on public.bank_movements
for insert to authenticated
with check (
  private.can_manage_members(business_id)
  and private.business_subscription_allows_writes(business_id)
  and created_by = (select auth.uid())
  and source_type is null
  and source_id is null
  and transfer_id is null
  and movement_type in ('income','expense','adjustment_in','adjustment_out')
  and movement_date <= ((now() at time zone 'America/Bogota'))::date
  and exists (
    select 1
    from public.bank_accounts a
    where a.id = bank_movements.bank_account_id
      and a.business_id = bank_movements.business_id
      and a.is_active
      and a.currency_code = (
        select b.currency_code from public.businesses b where b.id = bank_movements.business_id
      )
      and bank_movements.movement_date >= a.opening_balance_date
  )
);

drop policy if exists cash_register_sessions_update_by_permission on public.cash_register_sessions;
create policy cash_register_sessions_update_by_permission on public.cash_register_sessions
for update to authenticated
using (
  private.business_subscription_allows_writes(business_id)
  and (
    opened_by = (select auth.uid())
    or private.can_manage_members(business_id)
  )
)
with check (
  private.business_subscription_allows_writes(business_id)
  and (
    opened_by = (select auth.uid())
    or private.can_manage_members(business_id)
  )
);

drop policy if exists assistant_memories_insert_own_business on public.assistant_memories;
create policy assistant_memories_insert_own_business on public.assistant_memories
for insert to authenticated
with check (
  user_id = (select auth.uid())
  and exists (
    select 1 from public.business_members bm
    where bm.business_id = assistant_memories.business_id
      and bm.user_id = (select auth.uid())
  )
  and private.business_subscription_allows_writes(business_id)
);

drop policy if exists assistant_memories_update_own_business on public.assistant_memories;
create policy assistant_memories_update_own_business on public.assistant_memories
for update to authenticated
using (
  user_id = (select auth.uid())
  and exists (
    select 1 from public.business_members bm
    where bm.business_id = assistant_memories.business_id
      and bm.user_id = (select auth.uid())
  )
  and private.business_subscription_allows_writes(business_id)
)
with check (
  user_id = (select auth.uid())
  and exists (
    select 1 from public.business_members bm
    where bm.business_id = assistant_memories.business_id
      and bm.user_id = (select auth.uid())
  )
  and private.business_subscription_allows_writes(business_id)
);

drop policy if exists assistant_memories_delete_own_business on public.assistant_memories;
create policy assistant_memories_delete_own_business on public.assistant_memories
for delete to authenticated
using (
  user_id = (select auth.uid())
  and exists (
    select 1 from public.business_members bm
    where bm.business_id = assistant_memories.business_id
      and bm.user_id = (select auth.uid())
  )
  and private.business_subscription_allows_writes(business_id)
);

drop policy if exists "Business owners can upload their logo files" on storage.objects;
create policy "Business owners can upload their logo files" on storage.objects
for insert to authenticated
with check (
  bucket_id = 'business-logos'
  and array_length(storage.foldername(name), 1) = 1
  and exists (
    select 1 from public.businesses b
    where b.id::text = (storage.foldername(objects.name))[1]
      and b.owner_user_id = (select auth.uid())
      and private.business_subscription_allows_writes(b.id)
  )
);

drop policy if exists "Business owners can update their logo files" on storage.objects;
create policy "Business owners can update their logo files" on storage.objects
for update to authenticated
using (
  bucket_id = 'business-logos'
  and array_length(storage.foldername(name), 1) = 1
  and exists (
    select 1 from public.businesses b
    where b.id::text = (storage.foldername(objects.name))[1]
      and b.owner_user_id = (select auth.uid())
      and private.business_subscription_allows_writes(b.id)
  )
)
with check (
  bucket_id = 'business-logos'
  and array_length(storage.foldername(name), 1) = 1
  and exists (
    select 1 from public.businesses b
    where b.id::text = (storage.foldername(objects.name))[1]
      and b.owner_user_id = (select auth.uid())
      and private.business_subscription_allows_writes(b.id)
  )
);

drop policy if exists "Business owners can delete their logo files" on storage.objects;
create policy "Business owners can delete their logo files" on storage.objects
for delete to authenticated
using (
  bucket_id = 'business-logos'
  and array_length(storage.foldername(name), 1) = 1
  and exists (
    select 1 from public.businesses b
    where b.id::text = (storage.foldername(objects.name))[1]
      and b.owner_user_id = (select auth.uid())
      and private.business_subscription_allows_writes(b.id)
  )
);

-- Reconcile all already-expired trials and paid periods immediately.
update public.business_subscriptions
set status = 'expired'::public.subscription_status,
    updated_at = now()
where status::text in ('trialing','active')
  and current_period_end is not null
  and current_period_end <= now();
