//// Lockfile reader for kits. Reads `manifest.toml` in a face or kit directory via
//// `lock_entries` in `gen_ffi.mjs` and classifies each package as yumemi-side, kit,
//// allowlisted Hex package, or other. When no lockfile is present, falls back to the
//// closure of path dependencies in `gleam.toml`. Unreadable packages retain their
//// `unreadable` reason instead of being silently dropped.
////
//// Kept separate from the validation module so both `emit/front` (bundling kit escapes
//// into `client.mjs`) and `kit` (validation rules) can share it.

import gleam/list
import gleam/string

/// A single package entry from the lockfile. `dir` is the local path for path deps,
/// or `<dir>/build/packages/<name>` for hex and git deps.
pub type Locked {
  Locked(
    name: String,
    version: String,
    /// `"hex"` | `"git"` | `"local"` (or `""` / raw value if unreadable)
    source: String,
    dir: String,
    /// `[yumemi] kit = true` in `gleam.toml`
    kit: Bool,
    requirements: List(String),
    /// Direct dependencies declared in the package's `gleam.toml`
    dependencies: List(String),
    /// Declared `yumemi` requirement (version range, `"path"`, `"git"`, or `""` if absent)
    yumemi_requirement: String,
    /// Reason the package could not be read (`""` when readable)
    unreadable: String,
    /// True when unreadability is caused by a missing `gleam.toml` (before `gleam deps download`)
    toml_missing: Bool,
  )
}

pub type Lock {
  Lock(present: Bool, packages: List(Locked))
}

/// Allowlisted general-purpose Hex packages reviewed by yumemi maintainers.
pub const allowed = ["gleam_stdlib", "gleam_json", "gleam_time", "gleeunit"]

/// The three yumemi packages (articles 41, 46, and 52): `yumemi` (runtime), `yumemi_gen` (generator,
/// in `[dev-dependencies]`), and `yumemi_auth` (auth). Face overrides and kits may directly import
/// only `yumemi` (article 48).
pub const framework_packages = ["yumemi", "yumemi_gen", "yumemi_auth"]

@external(javascript, "../../gen_ffi.mjs", "lock_entries")
fn lock_entries(
  dir: String,
) -> #(
  Bool,
  List(
    #(
      String,
      String,
      String,
      String,
      Bool,
      List(String),
      List(String),
      String,
      String,
      Bool,
    ),
  ),
)

pub fn read(dir: String) -> Lock {
  let #(present, entries) = lock_entries(dir)
  Lock(
    present: present,
    packages: list.map(entries, fn(entry) {
      let #(
        name,
        version,
        source,
        dir,
        kit,
        requirements,
        dependencies,
        yumemi_requirement,
        unreadable,
        toml_missing,
      ) = entry
      Locked(
        name: name,
        version: version,
        source: source,
        dir: dir,
        kit: kit,
        requirements: requirements,
        dependencies: dependencies,
        yumemi_requirement: yumemi_requirement,
        unreadable: unreadable,
        toml_missing: toml_missing,
      )
    }),
  )
}

/// Packages on the yumemi side: the three framework packages plus the transitive closure of their lock requirements.
pub fn yumemi_side(lock: Lock) -> List(String) {
  closure(lock.packages, framework_packages, [])
}

fn closure(
  packages: List(Locked),
  queue: List(String),
  seen: List(String),
) -> List(String) {
  case queue {
    [] -> list.reverse(seen)
    [name, ..rest] ->
      case list.contains(seen, name) {
        True -> closure(packages, rest, seen)
        False ->
          case list.find(packages, fn(item) { item.name == name }) {
            Ok(found) ->
              closure(packages, list.append(rest, found.requirements), [
                name,
                ..seen
              ])
            // a framework package the lock does not carry (an app without `yumemi_auth`) is not on the yumemi side
            Error(_) -> closure(packages, rest, seen)
          }
      }
  }
}

/// A package qualifies as a kit when `[yumemi] kit = true`, source is `local` or `git`, and it is readable.
pub fn is_kit(locked: Locked) -> Bool {
  locked.kit
  && locked.unreadable == ""
  && { locked.source == "local" || locked.source == "git" }
}

pub fn kits(lock: Lock) -> List(Locked) {
  list.filter(lock.packages, is_kit)
}

/// Package names accepted for bundling (article 52) and imports (article 48): yumemi-side, kits, and allowlisted Hex packages.
pub fn accepted(lock: Lock) -> List(String) {
  let side = yumemi_side(lock)
  lock.packages
  |> list.filter(fn(locked) {
    is_kit(locked)
    || { list.contains(side, locked.name) && side_source_ok(locked) }
    || { list.contains(allowed, locked.name) && locked.source == "hex" }
  })
  |> list.map(fn(locked) { locked.name })
  |> list.append(case lock.present {
    // Without a lockfile, yumemi's Hex transitive closure is unavailable; keep yumemi itself and its direct dependencies.
    False -> side
    True -> []
  })
  |> list.unique
}

/// Source check for yumemi-side packages: the three framework packages may be `hex` or `local`; all others must be `hex`.
pub fn side_source_ok(locked: Locked) -> Bool {
  case list.contains(framework_packages, locked.name) {
    True -> locked.source == "hex" || locked.source == "local"
    False -> locked.source == "hex"
  }
}

/// Escape modules (`<kit dir>/src/escapes/*.mjs`) grouped by kit. Only names matching `[a-z][a-z0-9_]*` are included.
pub fn kit_escapes(dir: String) -> List(#(String, List(String))) {
  read(dir)
  |> kits
  |> list.map(fn(kit) { #(kit.name, escape_names(kit.dir)) })
  |> list.filter(fn(pair) { pair.1 != [] })
  |> list.sort(fn(left, right) { string.compare(left.0, right.0) })
}

@external(javascript, "../../gen_ffi.mjs", "escape_names")
fn escape_names(dir: String) -> List(String)
