//// Live-signal Durable Object and signed tokens (API side).
//// The generator writes the `live` destination table (`service -> [entity, root_id_column]`) into `registry.mjs`,
//// `http_runtime.mjs` passes it to the HTTP entry point, and `shell.mjs` exports `YumemiLive`.
//// Token, WebSocket, and signal behavior are verified under workerd via `yumemi_live_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/gear
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_live_test_ffi.mjs", "live_check")
fn live_check() -> String

fn files_of(units: List(source.Unit)) -> List(#(String, String)) {
  let assert Ok(app) = reader.read(units)
  back.emit(app, units, hash.of(units), [], []).files
  |> list.map(fn(file) { #(file.path, file.text) })
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

/// Only services with a root entity appear in `live`; create (`note_create`) and list (`note_list`) are excluded.
/// Read entries are restricted to `server.live_reads` (populated from `Live` blocks on face pages), so in the headless
/// `notes` fixture even `note_read` is absent and emits no token. All writes with a root entity are included.
pub fn registry_has_the_live_table_test() {
  let assert Ok(units) = source.load("gen/fixtures/notes")
  let files = files_of(units)
  let registry = text_of(files, "src/gen/registry.mjs")
  string.contains(
    registry,
    "export const live = {\n  note_delete: ['note', 'id'],\n  note_edit: ['note', 'id'],\n};\n",
  )
  |> should.be_true
  string.contains(registry, "note_read: [") |> should.be_false
  string.contains(registry, "note_create: [") |> should.be_false
  string.contains(registry, "note_list: [") |> should.be_false
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(http, "import { registry, live } from './registry.mjs';")
  |> should.be_true
  string.contains(http, "http({registry,live,attached,")
  |> should.be_true
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "export { YumemiLive } from '../../yumemi/yumemi/server/worker.mjs';\n",
  )
  |> should.be_true
}

/// Only reads listed in `server.live_reads` are added to the table; reads without a root entity are ignored even if listed.
pub fn registry_lists_only_live_reads_test() {
  let assert Ok(units) = source.load("gen/fixtures/notes")
  let assert Ok(app) = reader.read(units)
  let app =
    model.App(
      ..app,
      server: model.Server(..app.server, live_reads: ["note_read", "note_list"]),
    )
  let registry =
    back.emit(app, units, hash.of(units), [], []).files
    |> list.map(fn(file) { #(file.path, file.text) })
    |> text_of("src/gen/registry.mjs")
  string.contains(
    registry,
    "export const live = {\n  note_delete: ['note', 'id'],\n  note_edit: ['note', 'id'],\n  note_read: ['note', 'id'],\n};\n",
  )
  |> should.be_true
  string.contains(registry, "note_list: [") |> should.be_false
}

/// Gear Durable Objects cannot use the reserved class name `YumemiLive` (exported by the generated shell);
/// detected via the gear's `gleam.toml` `durable_objects` entry as a conflict (article 85, exit 4).
pub fn the_class_name_is_reserved_test() {
  let base = "build/live_reserved"
  let _ = simplifile.delete(base)
  let assert Ok(_) = simplifile.create_directory_all(base <> "/app")
  let assert Ok(_) = simplifile.create_directory_all(base <> "/lv/src")
  let assert Ok(_) =
    simplifile.write(
      base <> "/app/gleam.toml",
      "name = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nlv = { path = \"../lv\" }\n",
    )
  let assert Ok(_) =
    simplifile.write(
      base <> "/lv/gleam.toml",
      "name = \"lv\"\nversion = \"0.1.0\"\n\n[yumemi]\ngear = true\n\n[yumemi.targets.workers]\nmodule = \"live_do\"\ndurable_objects = [{ class = \"YumemiLive\", adapter = \"LiveDo\", methods = [\"get\"] }]\n",
    )
  let assert Ok(_) =
    simplifile.write(
      base <> "/lv/src/live_do.mjs",
      "export class LiveDo { get() { return 1; } }\n",
    )
  let assert Ok(units) = source.load("gen/fixtures/notes")
  let assert Ok(app) = reader.read(units)
  let notes = gear.notes(app, base <> "/app")
  let _ = simplifile.delete(base)
  notes
  |> list.any(fn(note) {
    note.class == stop.Conflict
    && string.contains(
      note.text,
      "durable_objects: the class \"YumemiLive\" collides with the signal's YumemiLive (0.14)",
    )
    && string.contains(note.text, "(article 85)")
  })
  |> should.be_true
}

/// Workerd integration suite covering tokens, WebSocket handshake validation (signature, expiry, party, Origin),
/// signal delivery, isolation of write responses from publish failures, expiry closing with injected clocks,
/// browser-bound anonymous tokens, key rotation, API-key entries, origin hooks, post-commit throws, DO fetch errors,
/// and omitting token headers for reads outside the live table.
pub fn live_on_workerd_test() {
  let out = live_check()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(94)
}
