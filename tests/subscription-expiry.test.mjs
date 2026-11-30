import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const app = await readFile(new URL("../src/App.jsx", import.meta.url), "utf8");
const css = await readFile(new URL("../src/styles.css", import.meta.url), "utf8");
const writeGate = await readFile(new URL("../supabase/migrations/20261127000100_enforce_read_only_after_subscription_expiry.sql", import.meta.url), "utf8");
const writeTriggers = await readFile(new URL("../supabase/migrations/20261127000200_guard_all_business_mutations_after_expiry.sql", import.meta.url), "utf8");
const accessRpc = await readFile(new URL("../supabase/migrations/20261127000400_add_safe_subscription_access_summary.sql", import.meta.url), "utf8");
const adminExpiry = await readFile(new URL("../supabase/migrations/20261127000500_reconcile_expired_paid_subscriptions.sql", import.meta.url), "utf8");
const workflow = await readFile(new URL("../.github/workflows/build.yml", import.meta.url), "utf8");

test("subscription UI fails closed while checking and after an access-check error", () => {
  assert.match(app, /status: "checking"[\s\S]*can_write: false/);
  assert.match(app, /status: "verification_error"[\s\S]*can_write: false/);
  assert.match(app, /businessSubscription\?\.business_id !== activeBusiness\.id[\s\S]*businessSubscription\?\.can_write !== true/);
  assert.match(app, /businessSubscription\.can_write === true/);
  assert.match(app, /window\.setInterval\(\(\)=>\{ void refreshSubscriptionAccess\(false\); \},30000\)/);
  assert.match(app, /window\.addEventListener\("focus",onFocus\)/);
  assert.match(app, /document\.addEventListener\("visibilitychange",onVisibility\)/);
  assert.match(app, /Date\.now\(\) >= subscriptionPeriodEnd/);
  assert.match(app, /No pudimos verificar tu suscripción/);
});

test("expired subscriptions lose write permissions without losing read permissions", () => {
  assert.match(app, /subscriptionReadOnly && String\(permission\)\.endsWith\("_manage"\)/);
  assert.match(app, /const isBusinessOwner = activeBusiness\?\.role === "owner" && !subscriptionReadOnly/);
  assert.match(app, /Puedes consultar y descargar tu información/);
  assert.match(app, /modo de solo consulta/);
});

test("database write gate accepts only currently valid trials and paid periods", () => {
  assert.match(writeGate, /s\.status::text in \('trialing', 'active'\)/);
  assert.match(writeGate, /s\.current_period_end > now\(\)/);
  assert.match(writeGate, /right\(p_permission, 5\) = '_view'/);
  assert.match(writeGate, /or private\.business_subscription_allows_writes\(p_business_id\)/);
});

test("all business-scoped row mutations are guarded at the database layer", () => {
  assert.match(writeTriggers, /before insert or update or delete on public\.%I/);
  assert.match(writeTriggers, /private\.enforce_business_subscription_writable\(\)/);
  assert.match(writeTriggers, /SUBSCRIPTION_EXPIRED/);
  const excludedTables = writeTriggers.split("and c.relname not in (")[1]?.split(")")[0] || "";
  assert.doesNotMatch(excludedTables, /public_store_orders|public_store_order_items/);
});

test("every business member can read their subscription status, but cannot spoof another business", () => {
  assert.match(accessRpc, /auth\.uid\(\) is null or not exists/);
  assert.match(accessRpc, /bm\.business_id = p_business_id and bm\.user_id = auth\.uid\(\)/);
  assert.match(accessRpc, /'can_write', v_can_write/);
  assert.match(accessRpc, /grant execute on function public\.get_business_subscription_access\(uuid\) to authenticated/);
});

test("read-only presentation hides mutation controls while preserving filter inputs", () => {
  assert.match(css, /\.app-shell\.subscription-read-only:not\(\.platform-admin-view\)/);
  assert.match(css, /\.primary-button/);
  assert.match(css, /\.secondary-button/);
  assert.match(css, /button\[type="submit"\]/);
  assert.doesNotMatch(css.slice(css.lastIndexOf("/* Read-only subscription enforcement")), /form input:not\(\[type="search"\]\)/);
});

test("production workflow verifies that the subscription lock reached the public frontend bundles", () => {
  assert.match(workflow, /Verify subscription read-only gate in production frontend/);
  assert.match(workflow, /get_business_subscription_access/);
  assert.match(workflow, /Verificando tu suscripción/);
  assert.match(workflow, /subscription-read-only-notice/);
});

test("admin reconciliation expires overdue trials and paid subscriptions", () => {
  assert.match(adminExpiry, /status::text in \('trialing','active'\)/);
  assert.match(adminExpiry, /current_period_end <= now\(\)/);
  assert.match(adminExpiry, /public\.is_platform_admin\(\)/);
});
