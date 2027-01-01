//// Determines from declarations which Services return 202 Accepted over HTTP.
////
//// Unless a consumer treats `commit` solely as an interpretation boundary (`boundaries`), the
//// runtime writes to the outbox and returns `False`, ending the step with `Accepted`. HTTP turns
//// that into 202 with `{<root>: id}` (in framework `server/http.mjs`'s `outcomeResponse`; the field
//// name may be overridden by a `respond` hook).
//// Therefore, any Service whose source contains `step.commit(` and is not a boundary returns 202.

import gleam/list
import gleam/string
import yumemi_gen/internal/model.{type App, type Service}
import yumemi_gen/internal/source.{type Unit}

@external(javascript, "../../gen_ffi.mjs", "queue_calls")
fn queue_calls(source: String) -> List(String)

/// Returns whether the Service has work after `commit` and responds with 202 Accepted over HTTP.
pub fn accepts(app: App, units: List(Unit), service: Service) -> Bool {
  let source = source_of(units, service.module)
  string.contains(source, "step.commit(")
  && !{
    queued(app, units, service.module) && boundary(app, units, service.module)
  }
}

/// Returns whether the queue kind (a Service invoked via `step.call_write(queue.<kind>(`) imports
/// a send connector. For these consumers, `commit` is only an interpretation boundary and the
/// outbox entry is closed after delivery completes (the runtime's `boundaries`).
pub fn boundary(app: App, units: List(Unit), kind: String) -> Bool {
  let source = source_of(units, kind)
  app.server.connectors
  |> list.filter(fn(connector) {
    list.any(connector.ports, fn(port) {
      case port {
        model.SendPort(..) -> True
        _ -> False
      }
    })
  })
  |> list.map(fn(connector) { "gen/connector/" <> connector.name })
  |> list.any(fn(path) {
    string.contains(source, "import " <> path)
    || string.contains(source, "import " <> string.drop_start(path, 4))
  })
}

fn queued(app: App, units: List(Unit), kind: String) -> Bool {
  list.any(app.services, fn(service) {
    list.contains(queue_calls(source_of(units, service.module)), kind)
  })
}

fn source_of(units: List(Unit), module: String) -> String {
  case list.find(units, fn(unit) { unit.path == "service/" <> module }) {
    Ok(unit) -> unit.text
    Error(_) -> ""
  }
}
