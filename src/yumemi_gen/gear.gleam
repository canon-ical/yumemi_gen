//// The `yumemi gear check` stage.
////
//// ```sh
//// gleam run -m yumemi_gen/gear -- --gear <gear dir>
//// ```
////
//// Applies the gear articles to one gear package, independent of any app: its provenance mark, the imports of its
//// JavaScript, and the environment it reads. Exit code 0 means every article holds.
////
//// The full reference is at <https://yumemi.dev/references/cli>.

import yumemi_gen/internal/gear

/// Runs the gear check. Argument: `--gear <gear dir>`.
pub fn main() {
  gear.main()
}
