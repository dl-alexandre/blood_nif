# Review log

Findings per phase, what changed, and what is still open.

## Phase 1 (reviewed at 32c4e1d)

| # | Finding | Outcome |
|---|---|---|
| 1 | No upgrade callback, so loading new module code while old code exists failed with `on_load_failure`. | Fixed, tested over five upgrade and purge rounds. |
| 2 | Blood registers thread-exit hooks (`_tlv_atexit` on Darwin, a pthread key on Linux) inside the NIF image. Purging the module unmaps that image while scheduler threads still hold the hooks. | Fixed: the image is pinned at load. |
| 3 | A trap returned `{:error, :blood_trap}` in place of an integer and no test reached it. | Fixed: it raises `ErlangError` with `{:blood_trap, code, message}`. Tested, including on concurrent callers. This departs from the first draft of DESIGN.md. |
| 4 | The build directory lived in `priv/native`, so an interrupted build could ship in a release, and a recycled OS pid made `File.mkdir!` fail. | Fixed: scratch lives outside `priv`. |
| 5 | The whole Blood runtime was exported from the bundle. | Fixed: only `nif_init` is visible on macOS. The Linux flags are untested. |
| 6 | `erl_nif.h` was only looked up under `erts-*/include`. | Fixed: falls back to `usr/include`, then fails with a clear message. |
| 7 | C was built without optimisation or warnings. | Fixed: `-O2 -Wall -Wextra -Werror`. |
| 8 | Every compile rebuilds, there is no staleness check. | Addressed in phase 2. |

Checked and sound: the byte range check happens before narrowing, a borrowed
binary is never kept past the call, Blood installs no signal handlers, and a
successful call clears the previous trap record on that thread.

A trap jumps over Blood's destructors. Heap memory owned by the trapped call
can leak, so a trap is a bug to fix and not a control-flow tool.
