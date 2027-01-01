// Before running `gleam build` on a copied test face, let Gleam itself write `build/packages/<name>.config_fingerprint`
// for the path dependency (`yumemi`). Without that fingerprint, Gleam (1.19.2) treats the manifest as stale and
// re-resolves versions against the Hex API, which hits rate limits when fresh test copies build concurrently.
// Gleam writes the fingerprint before resolving versions, so running `gleam deps download` once through an unreachable
// proxy fails fast (~1s) while creating the fingerprint; subsequent builds reuse the manifest without network calls.
// We never synthesize the fingerprint ourselves because its format is Gleam-internal.
// Copies whose requirements were rewritten (e.g. adding dependencies) still trigger re-resolution.
// Gleam only checks a path dependency when its `gleam.toml` is newer than the fingerprint, so changes to `yumemi`'s
// dependencies must also update the fixture manifests or copied builds will fail to compile.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const dead = "http://127.0.0.1:9";
const deadEnv = { ...process.env, HTTPS_PROXY: dead, HTTP_PROXY: dead, https_proxy: dead, http_proxy: dead, ALL_PROXY: dead };

function hasFingerprint(face) {
  const packages = path.join(face, "build/packages");
  return fs.existsSync(packages) && fs.readdirSync(packages).some((name) => name.endsWith(".config_fingerprint"));
}

/** Ensure `face` has a config fingerprint file. Returns `{ status, fingerprint, text }` (`status` is `null` if skipped). */
export function primeFingerprint(face) {
  if (hasFingerprint(face)) return { status: null, fingerprint: true, text: "" };
  const result = spawnSync("gleam", ["deps", "download"], { cwd: face, env: deadEnv, encoding: "utf8", timeout: 60000 });
  return { status: result.status, fingerprint: hasFingerprint(face), text: `${result.stdout ?? ""}${result.stderr ?? ""}` };
}
