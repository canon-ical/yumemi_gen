// Test helper: temporarily points the OS temp dir to an unwritable directory while running `thunk`.
import os from "node:os";
import path from "node:path";

export function with_unwritable_tmpdir(thunk) {
  const saved = process.env.TMPDIR;
  process.env.TMPDIR = path.join(os.tmpdir(), "yumemi-g3-no-such-dir", "deeper");
  try {
    return thunk();
  } finally {
    if (saved === undefined) delete process.env.TMPDIR;
    else process.env.TMPDIR = saved;
  }
}
