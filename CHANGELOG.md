# Changelog

## [1.0.0] - 2027-01-01

First release of `yumemi_gen` as its own package. Until `yumemi` 0.21 the generator was the `yumemi/gen`, `yumemi/kit` and `yumemi/new` modules of the `yumemi` package.

### Breaking changes

- **Package split**: the generator, `yumemi new`, `yumemi kit` and `yumemi gear` moved out of `yumemi`. Add `yumemi_gen` to `[dev-dependencies]`; its parser dependencies (`glance`, `glexer`, `simplifile`, `argv`) no longer reach your production dependencies.
- **Commands**: `gleam run -m yumemi/gen` is now `gleam run -m yumemi_gen`; `yumemi/gen/gear` is `yumemi_gen/gear`; `yumemi/kit` is `yumemi_gen/kit`.
- **Builder declarations**: the readers understand the `pub fn` declarations of `yumemi` 1.0 (`entries()`, `routes()`, `gate()`, `page()`, `layout()`, `theme()`, ...) built with constructor functions and `with_*` builders: variables, pipelines, nested calls and list items, up to 32 levels. An unknown `with_*`, a parameterised declaration, or dynamic control flow (`use`, `case`) stops the generator with exit code 4 and names the declaration.
- **Auth is read, not imported**: the generator reads `auth()` and `auth_connectors()` (`yumemi_auth`, `yumemi_auth/idp`, `yumemi_auth/text`) from the syntax tree and never links `yumemi_auth`. The default texts are not expanded into generated files: `src/gen/auth/config.mjs` calls `resolveTexts(base, overrides)` of `yumemi_auth` with only the base locale and your overrides, so text improvements in `yumemi_auth` need no new generator release. A connector named in both `connectors()` and `auth_connectors()` is generated as one `src/gen/connector/<name>.gleam` with the ports of both (the shape `yumemi_gen/migrate` writes for a 0.x connector that mixed Auth ports with others).
- **Generated imports**: generated runtime files import the auth task and auth client modules from `yumemi_auth` and pass `authTask` to `runtime(spec)` only for apps that declare `auth()` or an `AuthTask` port.

### Added

- `yumemi_gen/migrate`: a deterministic migrator from the 0.x declaration style to the 1.0 builders (`gleam run -m yumemi_gen/migrate -- <dir>`).
- Article 92: `auth()` or `auth_connectors()` without `yumemi_auth` in `[dependencies]` stops the generator (exit code 4).
- Articles 41, 46, 48 and 52 understand the three packages `yumemi`, `yumemi_gen` and `yumemi_auth` (and `gleeunit`) in the lock of an app; faces and kits still import only `yumemi`.
- `SECURITY.md`.

### Changed

- All public documentation is in English and links to <https://yumemi.dev/references>.
- `yumemi new` writes `yumemi >= 1.0.0 and < 2.0.0` and `yumemi_gen` under `[dev-dependencies]`, and the project template uses the builders.
- The test fixtures and tests are self-contained: no commit of the Forgejo repository is read, and PostgreSQL tests use a short socket directory under the operating system's temporary directory.
- Number literals with `_` separators, as `gleam format` writes them (`86_400`, `12_000.5`), read as the same number wherever a declaration takes an `Int` or a `Float`.
