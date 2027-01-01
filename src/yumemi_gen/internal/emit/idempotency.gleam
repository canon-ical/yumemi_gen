//// Idempotency keys — DDL and SQL for `framework.idempotency`.
////
//// - `db/framework/idempotency.sql` — table and index DDL. Emitted by the generator for every app
////   declaring `src/server.gleam`, and applied to the app database separately by the migration step.
//// - Default SQL `framework/idempotency_{find,record,repair,sweep}` — added to `sql.mjs`
////   (overridable by app-provided SQL).
////
//// Recorded at the start of write transactions (`yumemi/server/runtime.mjs`'s `finish`). The
//// unique constraint on `(party, key)` rolls back concurrent duplicates. Rows older than the
//// retention window (default 24h, env `IDEMPOTENCY_RETENTION_HOURS`) are purged by cron via
//// `yumemi/server/cron.mjs`'s `purgeIdempotency`.

import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}

pub fn files() -> List(File) {
  [File(path: "db/framework/idempotency.sql", text: ddl())]
}

pub fn queries() -> List(#(String, String)) {
  let f = schema.framework
  [
    #(
      "framework/idempotency_find",
      "-- GENERATED from framework.idempotency_find — do not edit\n"
        <> "SELECT request_hash,result FROM "
        <> f
        <> ".idempotency WHERE party=$1 AND key=$2;\n",
    ),
    #(
      "framework/idempotency_record",
      "-- GENERATED from framework.idempotency_record — do not edit\n"
        <> "INSERT INTO "
        <> f
        <> ".idempotency(party,key,request_hash,result,created_at) VALUES($1,$2,$3,$4::jsonb,$5::timestamptz);\n",
    ),
    #(
      "framework/idempotency_repair",
      "-- GENERATED from framework.idempotency_repair — do not edit\n"
        <> "UPDATE "
        <> f
        <> ".idempotency SET result=$3::jsonb WHERE party=$1 AND key=$2;\n",
    ),
    #(
      "framework/idempotency_sweep",
      "-- GENERATED from framework.idempotency_sweep — do not edit\n"
        <> "DELETE FROM "
        <> f
        <> ".idempotency WHERE created_at<$1::timestamptz;\n",
    ),
  ]
}

/// Header hash is computed from the DDL body (independent of app inputs; changes with framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.idempotency [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row with the resulting response per `Idempotency-Key` of a write request.
-- party is the party of the session or API key; otherwise the browser mark (`browser:<id>`) or `anonymous`.
-- request_hash is the SHA-256 of the Service name and fields (a different body with the same key is 409). result is the response status, type and body.
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".idempotency (
  party text NOT NULL,
  key text NOT NULL,
  request_hash text NOT NULL,
  result jsonb NOT NULL,
  created_at timestamptz NOT NULL,
  CONSTRAINT idempotency_pkey PRIMARY KEY (party, key)
);
-- cron deletes rows past the retention period (`framework/idempotency_sweep`)
CREATE INDEX IF NOT EXISTS idempotency_created_at ON "
  <> f
  <> ".idempotency (created_at);
"
}
