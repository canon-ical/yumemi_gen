# yumemi_gen

[![Package Version](https://img.shields.io/hexpm/v/yumemi_gen)](https://hex.pm/packages/yumemi_gen)
[![Hex Docs](https://img.shields.io/badge/hex-docs-ffaff3)](https://hexdocs.pm/yumemi_gen/)
[![Website](https://img.shields.io/badge/web-yumemi.dev-8a63ca)](https://yumemi.dev)

The code generator, project scaffolder and kit / gear verifier of [yumemi](https://yumemi.dev), a declarative
full-stack web framework for [Gleam](https://gleam.run) on Cloudflare Workers and AWS Lambda.

`yumemi_gen` reads the declarations of your app (`pub fn` builders such as `entries()`, `routes()` and `gate()`)
with the [`glance`](https://hex.pm/packages/glance) parser, never by compiling them, and writes everything around your
logic: types, codecs, reads, authorization checks, writes, the route table, the SQL and the front-end shells. It also
carries `yumemi new`, `yumemi kit`, `yumemi gear` and `yumemi_gen/migrate`, the migrator from the pre-1.0 declaration
style.

## Quick Start

Requirements: Gleam 1.14 or newer, Node.js 24 and Wrangler 4 (for Cloudflare Workers).

Create an app, then generate the code around it:

```sh
yumemi new hello    # the shell command installed once with the steps at https://yumemi.dev/start
cd hello
gleam run -m yumemi_gen -- . .
cd www && gleam test
```

To add the generator to an existing app, list it as a development dependency, so that its parser dependencies never
reach production:

```toml
[dependencies]
yumemi = ">= 1.0.0 and < 2.0.0"

[dev-dependencies]
yumemi_gen = ">= 1.0.0 and < 2.0.0"
```

If `src/server.gleam` declares `auth()` or `auth_connectors()`, also add `yumemi_auth` to `[dependencies]` (the
generator stops with article 92 otherwise). `yumemi_gen` itself never depends on `yumemi_auth`.

Moving an app from `yumemi` 0.x declarations (`pub const entries = [Http(..)]`) to the 1.0 builders is mechanical:

```sh
gleam run -m yumemi_gen/migrate -- <app dir>
```

## Package Architecture

| Package | Role | Depends on |
|---|---|---|
| `yumemi` | Runtime and declaration vocabulary | `gleam_stdlib`, `sketch` |
| `yumemi_gen` | Code generator, scaffolder, kit / gear verifier (this package, `[dev-dependencies]`) | `yumemi` |
| `yumemi_auth` | Isolated identity provider, OAuth server and session authentication | `yumemi` |

The public modules are `yumemi_gen` (the generator), `yumemi_gen/new`, `yumemi_gen/kit` and `yumemi_gen/gear`. They
are command-line entry points; everything else is internal and hidden from the documentation.

## Documentation & References

- Getting started: <https://yumemi.dev/start>
- Guides: <https://yumemi.dev/guide>
- Concepts, the declaration vocabulary and the command-line reference: <https://yumemi.dev/references>

## License and Security

Apache-2.0, see [LICENSE](LICENSE). Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md); please
do not open a public issue for them.
