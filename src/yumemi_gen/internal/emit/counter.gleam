//// Windowed rate counters — DDL and SQL for `framework.counter`.
//// Emitted only when `server.quotas` is declared or `server.targets` includes `Lambda`
//// (output for apps without either is completely unchanged).
////
//// - `db/framework/counter.sql` — table and index DDL. Emitted by the generator and applied to the
////   app database separately by the migration step.
//// - Default SQL `framework/counter_{give,sweep,take}` — added to `sql.mjs` (overridable by app-provided SQL).
////
//// HTTP quotas (`http.mjs`'s `quota`) use calendar-day windows and Lambda rate limiting
//// (`target/lambda.mjs`'s `limit`) uses 1-minute windows; both increment atomically via
//// `framework/counter_take` (`yumemi/server/counter.mjs`). Quotas decrement by 1 via
//// `framework/counter_give` when a Service fails with 5xx. Stale windows (older than 2 days before
//// the window start) are purged alongside idempotency keys by `sweepCounters`.

import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}

pub fn files() -> List(File) {
  [File(path: "db/framework/counter.sql", text: ddl())]
}

pub fn queries() -> List(#(String, String)) {
  let f = schema.framework
  [
    #(
      "framework/counter_give",
      "-- GENERATED from framework.counter_give — do not edit\n"
        <> "UPDATE "
        <> f
        <> ".counter SET n=n-1 WHERE name=$1 AND key=$2 AND window_start=$3::timestamptz AND n>0;\n",
    ),
    #(
      "framework/counter_sweep",
      "-- GENERATED from framework.counter_sweep — do not edit\n"
        <> "DELETE FROM "
        <> f
        <> ".counter WHERE window_start<$1::timestamptz;\n",
    ),
    #(
      "framework/counter_take",
      "-- GENERATED from framework.counter_take — do not edit\n"
        <> "INSERT INTO "
        <> f
        <> ".counter(name,key,window_start,n) VALUES($1,$2,$3::timestamptz,1)\n"
        <> "ON CONFLICT (name,key,window_start) DO UPDATE SET n="
        <> f
        <> ".counter.n+1 RETURNING n;\n",
    ),
  ]
}

/// Header hash is computed from the DDL body (independent of app inputs; changes with framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.counter [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per counting window (name, key, window start).
-- Quotas (`server.quotas`, named quota:<name>, calendar-day windows) and Lambda rate limits (named limit:<name>, 1-minute windows)
-- add with the one statement `framework/counter_take`. Apply before you deploy an app that declares `quotas` or a shell that declares `Lambda`.
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".counter (
  name text NOT NULL,
  key text NOT NULL,
  window_start timestamptz NOT NULL,
  n integer NOT NULL,
  CONSTRAINT counter_pkey PRIMARY KEY (name, key, window_start)
);
-- cron deletes rows whose window started more than 2 days ago (`framework/counter_sweep`)
CREATE INDEX IF NOT EXISTS counter_window_start ON "
  <> f
  <> ".counter (window_start);
"
}
