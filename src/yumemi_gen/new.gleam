//// The `yumemi new <name>` command.
////
//// Creates the app `<name>/` in the directory the command was run from, the way `gleam new` does, from the files
//// of the project template: a `yumemi` dependency, `yumemi_gen` under `[dev-dependencies]`, and a first page.
//// It stops when the directory already exists. Exit code 0 means created, 1 stopped, 2 a usage error.
////
//// The command is reached through `yumemi_gen/kit`; see <https://yumemi.dev/references/cli> and
//// <https://yumemi.dev/articles> for the guides.

import argv
import gleam/int
import gleam/io
import gleam/list
import gleam/result
import gleam/string
import simplifile
import yumemi_gen/new/template

/// Entry point: `gleam run -m yumemi_gen/new -- <directory to create the app in> <name>`, run from the yumemi home
/// (`~/.yumemi`), whose lock decides the `yumemi` requirement of the new app. The `yumemi new <name>` shell command
/// calls the same code through `yumemi_gen/kit`.
pub fn main() {
  case argv.load().arguments {
    [cwd, name] -> halt(run(absolute(cwd), absolute("."), [name]))
    _ -> {
      io.println_error(string.trim_end(usage()))
      halt(2)
    }
  }
}

@external(javascript, "./gen_ffi.mjs", "absolute")
fn absolute(dir: String) -> String

@external(javascript, "./gen_ffi.mjs", "halt")
fn halt(code: Int) -> Nil

/// `args` are the words after `new`. `cwd` is the absolute directory the command was run from, `home` the yumemi home.
pub fn run(cwd: String, home: String, args: List(String)) -> Int {
  case args {
    [name] -> create(cwd, name, home_requirement(home))
    _ -> {
      io.println_error(string.trim_end(usage()))
      2
    }
  }
}

/// Create `<cwd>/<name>` with `requirement` as the yumemi requirement (an `Error` is the reason it is not known).
/// Returns the exit code.
@internal
pub fn create(
  cwd: String,
  name: String,
  requirement: Result(String, String),
) -> Int {
  let dir = cwd <> "/" <> name
  case valid_name(name), simplifile.is_directory(dir), requirement {
    False, _, _ -> stop(bad_name(name))
    _, Ok(True), _ -> stop(exists(dir))
    _, _, Error(text) -> stop(text)
    True, _, Ok(requirement) ->
      case simplifile.is_file(dir) {
        Ok(True) -> stop(exists(dir))
        _ -> write(cwd, dir, name, requirement)
      }
  }
}

/// `git init` runs only after every file is written: a directory left half written by a failed write gets no `.git`.
fn write(cwd: String, dir: String, name: String, requirement: String) -> Int {
  let written =
    list.try_each(template.files(name, requirement), fn(file) {
      let full = dir <> "/" <> file.0
      use _ <- result.try(simplifile.create_directory_all(parent(full)))
      simplifile.write(full, file.1)
    })
  case written {
    Error(error) -> stop(cannot_write(dir, simplifile.describe_error(error)))
    Ok(_) ->
      case init_repo(cwd, dir) {
        Error(text) -> stop(git_failed(dir, text))
        Ok(_) -> {
          io.println(created(name, requirement))
          0
        }
      }
  }
}

/// `git init -q -b main` in `dir`, unless `cwd` is already inside a git work tree (no nested repo).
fn init_repo(cwd: String, dir: String) -> Result(Nil, String) {
  case inside_work_tree(cwd) {
    True -> Ok(Nil)
    False ->
      run_quiet("git", ["init", "-q", "-b", "main"], dir)
      |> git_result
  }
}

/// Whether `name` can name an app: a Gleam package name (`yumemi_gen/new/template.package_name`) that is not reserved.
fn valid_name(name: String) -> Bool {
  template.package_name(name) && !reserved(name)
}

/// Names an app may not take even though they are package names: `yumemi`, `gleam` and `gleam_…`.
fn reserved(name: String) -> Bool {
  name == "yumemi" || name == "gleam" || string.starts_with(name, "gleam_")
}

fn inside_work_tree(dir: String) -> Bool {
  case run_quiet("git", ["rev-parse", "--is-inside-work-tree"], dir) {
    #(0, "true", _) -> True
    _ -> False
  }
}

fn git_result(out: #(Int, String, String)) -> Result(Nil, String) {
  case out {
    #(0, _, _) -> Ok(Nil)
    #(_, stdout, stderr) -> Error(string.trim(stderr <> " " <> stdout))
  }
}

/// The yumemi requirement of a new app: one major of the yumemi the home locks (`1.0.3` → `>= 1.0.0 and < 2.0.0`), and
/// one minor before 1.0 (`0.19.2` → `>= 0.19.0 and < 0.20.0`).
fn home_requirement(home: String) -> Result(String, String) {
  case locked_yumemi(home) {
    "" -> Error(no_lock(home))
    version ->
      app_requirement(version)
      |> result.replace_error(bad_lock(home, version))
  }
}

/// `1.0.3` → `>= 1.0.0 and < 2.0.0`; a `0.x` version keeps one minor (`minor_requirement`).
@internal
pub fn app_requirement(version: String) -> Result(String, Nil) {
  case string.split(version, ".") {
    [major, ..] ->
      case int.parse(major) {
        Ok(number) if number >= 1 ->
          Ok(
            ">= "
            <> int.to_string(number)
            <> ".0.0 and < "
            <> int.to_string(number + 1)
            <> ".0.0",
          )
        _ -> minor_requirement(version)
      }
    _ -> Error(Nil)
  }
}

/// `0.19.2` → `>= 0.19.0 and < 0.20.0`. `yumemi_gen/kit.minor_requirement` (kits and gears) is this function.
@internal
pub fn minor_requirement(version: String) -> Result(String, Nil) {
  case string.split(version, ".") {
    [major, minor, ..] -> {
      use major <- result.try(int.parse(major))
      use minor <- result.try(int.parse(minor))
      let at = fn(minor) {
        int.to_string(major) <> "." <> int.to_string(minor) <> ".0"
      }
      Ok(">= " <> at(minor) <> " and < " <> at(minor + 1))
    }
    _ -> Error(Nil)
  }
}

fn parent(path: String) -> String {
  case string.split(path, "/") |> list.reverse {
    [_, ..rest] -> rest |> list.reverse |> string.join("/")
    [] -> path
  }
}

// ── words ────────────────────────────────────────────────────────────────────────

@internal
pub fn usage() -> String {
  "Usage: yumemi new <name>\n"
  <> "  Create the app <name>/ in the current directory: one page that says \"Hello, world!\".\n"
}

/// What a created app prints: the directory, the requirement and the next commands.
@internal
pub fn created(name: String, requirement: String) -> String {
  "Created "
  <> name
  <> " (yumemi "
  <> requirement
  <> ")\nNext:\n"
  <> {
    template.next_steps(name)
    |> list.map(fn(line) { "  " <> line })
    |> string.join("\n")
  }
}

fn stop(text: String) -> Int {
  io.println_error("Stopped: " <> text)
  1
}

fn bad_name(name: String) -> String {
  case template.package_name(name) {
    True ->
      "\""
      <> name
      <> "\" is reserved; yumemi, gleam and names starting with gleam_ cannot name an app"
    False ->
      "\""
      <> name
      <> "\" cannot name an app (start with a lower-case letter; use lower-case letters, digits and _)"
  }
}

fn exists(dir: String) -> String {
  dir <> " already exists"
}

fn no_lock(home: String) -> String {
  home
  <> "/manifest.toml has no locked yumemi. Run gleam deps download in your yumemi home first (the one-time setup)"
}

fn bad_lock(home: String, version: String) -> String {
  "cannot read the yumemi version " <> version <> " locked in " <> home
}

fn cannot_write(dir: String, reason: String) -> String {
  "cannot write " <> dir <> ": " <> reason
}

fn git_failed(dir: String, reason: String) -> String {
  "git init failed in " <> dir <> ": " <> reason
}

@external(javascript, "./gen_ffi.mjs", "locked_yumemi")
fn locked_yumemi(dir: String) -> String

@external(javascript, "./kit_ffi.mjs", "run_quiet")
fn run_quiet(
  command: String,
  args: List(String),
  cwd: String,
) -> #(Int, String, String)
