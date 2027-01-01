//// Cron execution leases — DDL and SQL for `framework.cron_lease`.
//// Emitted only when `server.targets` includes `Lambda` (output for apps without it is completely unchanged).
////
//// - `db/framework/cron_lease.sql` — table and index DDL. Emitted by the generator and applied to the
////   app database separately by the migration step.
//// - Default SQL `framework/cron_lease_{take,sweep}` — added to `sql.mjs` (overridable by app-provided SQL).
////
//// Workers and Lambda share the same cron schedule expressions and both fire on schedule. The
//// generated `scheduled` handler inserts `(expression, scheduled_time)` at startup via
//// `yumemi/server/cron.mjs`'s `takeLease`, and only the winner executes the job. Rows older than
//// 7 days before their scheduled time are purged alongside idempotency keys by `sweepLeases`.

import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}

pub fn files() -> List(File) {
  [File(path: "db/framework/cron_lease.sql", text: ddl())]
}

pub fn queries() -> List(#(String, String)) {
  let f = schema.framework
  [
    #(
      "framework/cron_lease_take",
      "-- GENERATED from framework.cron_lease_take — do not edit\n"
        <> "INSERT INTO "
        <> f
        <> ".cron_lease(cron,at) VALUES($1,$2::timestamptz) ON CONFLICT DO NOTHING RETURNING 1;\n",
    ),
    #(
      "framework/cron_lease_sweep",
      "-- GENERATED from framework.cron_lease_sweep — do not edit\n"
        <> "DELETE FROM "
        <> f
        <> ".cron_lease WHERE at<$1::timestamptz;\n",
    ),
  ]
}

/// Header hash is computed from the DDL body (independent of app inputs; changes with framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.cron_lease [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per cron wake (the 5-field Workers expression, scheduled time).
-- Both targets (Workers and Lambda) insert on the same wake, and only the one that inserts first runs the jobs (`framework/cron_lease_take`).
-- Apply before you deploy a shell that declares `Lambda` (wakes fail to take the lease until then).
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".cron_lease (
  cron text NOT NULL,
  at timestamptz NOT NULL,
  CONSTRAINT cron_lease_pkey PRIMARY KEY (cron, at)
);
-- cron deletes rows scheduled more than 7 days ago (`framework/cron_lease_sweep`)
CREATE INDEX IF NOT EXISTS cron_lease_at ON "
  <> f
  <> ".cron_lease (at);
"
}
