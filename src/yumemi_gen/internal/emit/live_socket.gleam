//// WebSocket connection registry — DDL and SQL for `framework.live_socket`.
//// Emitted only when `server.targets` includes `Lambda` (output for apps without it is completely unchanged).
////
//// - `db/framework/live_socket.sql` — table and index DDL. Emitted by the generator and applied to
////   the app database separately by the migration step.
//// - Default SQL `framework/live_socket_{put,to,drop,expired}` — added to `sql.mjs` (overridable by app-provided SQL).
////
//// On Lambda, live signals use API Gateway WebSockets. `$connect` records each token-verified
//// connection (`yumemi/server/live_socket.mjs`); signals look up destination rows and post to
//// `@connections`. Rows are deleted on `$disconnect`, `Gone`, or expiration (closed by cron before deletion).

import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}

pub fn files() -> List(File) {
  [File(path: "db/framework/live_socket.sql", text: ddl())]
}

pub fn queries() -> List(#(String, String)) {
  let f = schema.framework
  [
    #(
      "framework/live_socket_drop",
      "-- GENERATED from framework.live_socket_drop — do not edit\n"
        <> "DELETE FROM "
        <> f
        <> ".live_socket WHERE connection_id=ANY($1::text[]);\n",
    ),
    #(
      "framework/live_socket_expired",
      "-- GENERATED from framework.live_socket_expired — do not edit\n"
        <> "SELECT connection_id FROM "
        <> f
        <> ".live_socket WHERE exp<=$1::bigint ORDER BY exp LIMIT $2::integer;\n",
    ),
    #(
      "framework/live_socket_put",
      "-- GENERATED from framework.live_socket_put — do not edit\n"
        <> "INSERT INTO "
        <> f
        <> ".live_socket(connection_id,\"to\",party,exp) VALUES($1,$2,$3,$4::bigint)\n"
        <> "ON CONFLICT (connection_id) DO UPDATE SET \"to\"=EXCLUDED.\"to\",party=EXCLUDED.party,exp=EXCLUDED.exp;\n",
    ),
    #(
      "framework/live_socket_to",
      "-- GENERATED from framework.live_socket_to — do not edit\n"
        <> "SELECT connection_id,exp FROM "
        <> f
        <> ".live_socket WHERE \"to\"=$1;\n",
    ),
  ]
}

/// Header hash is computed from the DDL body (independent of app inputs; changes with framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.live_socket [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per signal connection on Lambda (API Gateway connection id, target, party, token expiry in seconds).
-- `$connect` inserts a connection whose token it checked (`framework/live_socket_put`); a signal looks rows up by target (`framework/live_socket_to`).
-- Apply before you deploy a shell that declares `Lambda` (until then `$connect` does not open, and signals are dropped with one log line).
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".live_socket (
  connection_id text NOT NULL,
  \"to\" text NOT NULL,
  party text,
  exp bigint NOT NULL,
  CONSTRAINT live_socket_pkey PRIMARY KEY (connection_id)
);
-- A signal looks up the rows of its target (`framework/live_socket_to`)
CREATE INDEX IF NOT EXISTS live_socket_to ON "
  <> f
  <> ".live_socket (\"to\");
-- The cron wake looks up expired rows (`framework/live_socket_expired`)
CREATE INDEX IF NOT EXISTS live_socket_exp ON "
  <> f
  <> ".live_socket (exp);
"
}
