//// DDL and SQL for the framework-owned `framework.system_nonce` table used for
//// cross-app signed call replay protection. Emitted only for apps that expose
//// signed HTTP endpoints (`systemHttp`) -- i.e. apps declaring `server.systems`
//// or a `Lambda` target in `server.targets` -- leaving output for other apps untouched.
////
//// - `db/framework/system_nonce.sql`: table and index DDL (generated; applied to the app DB separately).
//// - `framework/system_nonce_take`: default SQL added to `sql.mjs` (an app-level override wins).
////
//// Each verified request inserts its nonce (`takeNonce` in `yumemi/server/system.mjs`);
//// a primary key conflict rejects duplicates as replays (401, reason `replay`).
//// The same statement sweeps rows signed more than 10 minutes ago (twice the 5-minute window).

import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}

pub fn files() -> List(File) {
  [File(path: "db/framework/system_nonce.sql", text: ddl())]
}

pub fn queries() -> List(#(String, String)) {
  let f = schema.framework
  [
    #(
      "framework/system_nonce_take",
      "-- GENERATED from framework.system_nonce_take — do not edit\n"
        <> "WITH swept AS (DELETE FROM "
        <> f
        <> ".system_nonce WHERE at<$3::timestamptz)\n"
        <> "INSERT INTO "
        <> f
        <> ".system_nonce(nonce,at) VALUES($1,$2::timestamptz) ON CONFLICT DO NOTHING RETURNING 1;\n",
    ),
  ]
}

/// The header hash comes from the DDL body (independent of app inputs; changes with the framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.system_nonce [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per signed HTTP request between apps (nonce, signing time).
-- The primary key refuses a second insert of the same nonce, and that request is rejected as a replay (`framework/system_nonce_take`).
-- Apply before you deploy a shell that declares `systems` or `Lambda` (signed requests fail with 503 until then).
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".system_nonce (
  nonce text NOT NULL,
  at timestamptz NOT NULL,
  CONSTRAINT system_nonce_pkey PRIMARY KEY (nonce)
);
-- The same statement of the next request deletes rows signed more than 10 minutes ago (`framework/system_nonce_take`)
CREATE INDEX IF NOT EXISTS system_nonce_at ON "
  <> f
  <> ".system_nonce (at);
"
}
