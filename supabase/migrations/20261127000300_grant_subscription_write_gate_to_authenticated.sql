-- RLS policies and Storage policies invoke this boolean helper directly.
-- It reveals only whether a given business may write; the private schema is not exposed via the Data API.
grant execute on function private.business_subscription_allows_writes(uuid) to authenticated;