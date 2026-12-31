# Review log

The phase reports below describe 0.1.0. See the README for current platform results and DESIGN.md for the Blood loader in 0.2.0.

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

## Phase 4: distribution

| Finding | Outcome |
|---|---|
| Clang stamped the build machine's macOS version (27.2) on the library, though Blood targets 15.0. | Fixed: 15.0 unless `MACOSX_DEPLOYMENT_TARGET` is set. |
| Blood targets AVX2 on x86-64 and armv8.2 on Linux arm64, so a prebuilt library could crash on older processors. | Packaging on Linux requires an explicit `BLOOD_CPU`. |
| `-Werror` would break user builds on a newer clang. | Only ABI mismatches are errors. Generated C is checked separately with `-Wall -Wextra -Werror` and the clang analyzer. |
| Evaluating a checksum file would run code. | It is read as Erlang terms. |
| A mismatched download must not fall back to a build. | It stops the build. Tested with a tampered file. |

HTTPS downloads were checked by hand: a good host succeeds, a 404, a wrong host
name and a self-signed certificate are refused. The suite covers `file://`.

A demo project compiles against the library as a path dependency, rebuilds when
a file is added and runs from a release without blood_nif.

## Phase 5: release preparation

| Finding | Outcome |
|---|---|
| No generated NIF compiled on Linux: Blood's header included system headers before `_GNU_SOURCE` was defined, which hid `dladdr`. | Fixed. The first real Linux build found it. |
| The result callback `bnif_emit` was exported on Linux. | Fixed: hidden. A test reads the symbol table. |
| The packaging test failed on Linux, because it never set `BLOOD_CPU`. | Fixed, and the guard is now tested. |
| A poisoned resource kept its slot. About 65,000 traps used up the table until the VM stopped. | Fixed: the slot is freed on the trapping thread. Tested with 70,000 poisoned values, all still referenced. |
| An untested Blood version only printed a warning. | It stops the build unless `BLOOD_NIF_UNTESTED_BLOOD=1`. |
| The version was asked for in the project directory, not where the build runs. | Fixed. |
| Elixir 1.16 and 1.17 were claimed and never run. | The requirement is now 1.18. |

### Memory instrumentation

- The generated, hand-written shim and resource tests pass under
  AddressSanitizer on macOS arm64 and Linux arm64, with Blood code, Blood
  runtime and generated C instrumented. A deliberate overflow is caught first.
- LeakSanitizer on Linux arm64: 200 rounds of calls, failures, rejected
  arguments and resources leaked 0 bytes from our libraries. A leak planted in
  the generated C was reported.
- 200 rounds with two traps each leaked 3.8 MB, about what the trapped calls
  owned.
- ASan's DWARF unwinder (`fast_unwind_on_malloc=0`) kills the VM on arm64 Linux:
  a pointer authentication failure inside `libgcc_s`. The scripts use the default
  unwinder.
- Not covered: ThreadSanitizer, and the build and packaging tests under ASan.

### Stack overflow

A NIF cannot catch it, so the README gives three ways to avoid it. The step
budget and `+sssdcpu 8192` are both tested.

### What ran where

| Where | What |
|---|---|
| macOS arm64, OTP 28 | Full suite, ASan, smoke script, package consumer |
| macOS arm64, OTP 27 and 29 | Full suite |
| Linux arm64, Debian 13, OTP 27, clang 19 | Full suite, ASan, leaks, smoke script, package consumer |
| Linux arm64, Alpine 3.25, OTP 28, clang 23 | Full suite, with Blood under `gcompat` |
| Linux x86-64, Debian 13, OTP 27 | Full suite, under `qemu-user`. Three tests that compile needed more than the 60 second limit there and passed without it |
| Local Hex registry on localhost | The demo resolved, compiled and passed with `blood_nif` as a Hex dependency |
| GitHub Actions, at a4c6cc7 | All ten jobs passed on their first run: the full suite on Ubuntu 24.04 (x86-64 and arm64), macOS 15 and Alpine 3.25 (x86-64 and arm64), ASan on three hosts, leaks on Linux, and lint |

The other Linux runs used a temporary virtual machine without a network.

## Releasing

1. Set the version and its changelog entry, and let CI pass on `main`.
2. Push the tag `v<version>`. The release workflow runs CI again and then
   `ci/release-gate.sh`.
3. Publish by hand with `mix hex.publish`. No workflow does it.

## Open

Limits that need a change in Blood: stack overflow kills the VM, a trap leaks
what the call owned, the 65,536-slot table reserves slot zero, and the packed
format has no version of its own.
