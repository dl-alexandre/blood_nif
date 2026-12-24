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

## Phase 2: derive and generated bindings

Feasibility, tested against Blood 0.0.22:

| Question from DESIGN.md | Answer |
|---|---|
| Can a derive see a signature? | Yes. Parameters, conventions, nested types, `fails` types and doc comments all arrive as typed facts. |
| Can it read `@nif.dirty(.Cpu)` on a function? | No. Function headers refuse attributes (`not_built_yet`), so the schedule is part of the derive: `nif.Nif`, `nif.NifIo`, `nif.NifFast`. |
| Can it emit an `@export`? | No. `std.meta.Item.Fn` has no export name. The derive emits a descriptor function and Mix generates the exports. |
| Can it write sibling files? | No, same answer. |

Functions replace the proposed `service` block. A service would need a layer
to implement it and gains nothing here.

Findings while reviewing the first working version:

| Finding | Outcome |
|---|---|
| A Mix compiler task cannot know the module name, needs project configuration and rebuilt every time. | Replaced by building inside `use BloodNif`, with a content stamp. |
| `@external_resource` misses newly added files. | A companion module answers `__mix_recompile__?`. It has no `on_load`, so Mix can load it safely. |
| `Option<Option<T>>` and an Option of an enum with a `Nil` variant are ambiguous as terms. | Refused at build time. |
| A list of empty structs packs to no bytes, so its length could not be bounded. | Refused at build time. |
| Erlang has no NaN or infinity. | Raises `{:blood_nif, :non_finite_float}`. |
| `bind.Pack` wants map keys in order, large Erlang maps have none. | Sorted before encoding, tested past 32 keys. |

## Phase 3: resources

| Finding | Outcome |
|---|---|
| A pinned image stays registered under its path, so `dlopen` returned the old library after an upgrade and edited code silently did not run. Introduced by the phase 1 pin and caught by a test here. | Fixed: library names carry a content hash and replaced builds are removed. |
| A value belongs to the slot table of the image that made it. | A reference from an older image raises `:stale_resource` and is freed by its own image. |
| A trap during a borrow leaves the value half changed. | Blood takes the value away and every later use raises `:poisoned_resource`. |
| Two locks taken in argument order can deadlock. | Locked in address order, tested with opposing callers. Passing one value twice is `badarg`. |
| Waiting on a lock would stall an ordinary scheduler. | `nif.NifFast` with a resource parameter is refused at build time. |

Resident memory stayed flat over repeated large resources, structs, failures,
traps and rejected arguments.

Open: each image holds at most 65,536 live values, and a poisoned value keeps
its slot until the VM stops.
