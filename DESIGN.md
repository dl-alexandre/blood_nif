# How blood_nif works

## From a signature to a library

1. Mix stages the user's package, the bundled `nif` package and a generated
   calls package in a versioned workspace under `_build`. A compiler change
   must not reuse the old Blood store.
2. `blood check` reports errors at their source. `blood map` finds the derived
   names. Each derive emits one hex-encoded descriptor literal so the build
   can read `blood --json show --expanded` without compiling a helper program
   or interpreting string escapes.
3. `BloodNif.Descriptor` checks the signatures, including directions, ownership,
   allowed selectors, arities and recursive types. `BloodNif.Codegen` emits
   the Elixir stubs and the Blood functions, scheduler flags and type tables.
4. Blood produces a static library. The system linker exports only `nif_init`
   and leaves the `enif_*` imports to the running BEAM. Linux uses ELF symbol
   binding at load with `-z now`. macOS uses a bundle with dynamic lookup.
5. Only `shim:` builds request a C header and invoke Clang to link the user's
   own registration and callbacks. The user supplies the Elixir stubs.

Blood's [static library backend](https://github.com/anomalyco/blood/blob/v0.0.30/compiler/emit/cc_digest.blood)
can compile LLVM IR in process using libLLVM. The build stamp includes the
backend and library overrides. The cold build in `ci/no-clang.exs` uses a
fresh workspace and a search path containing only Blood, archive tools, the
linker and, on macOS, `xcrun`. This excludes versioned Clang drivers as well
as `clang`. The import test checks the linked library with `nm`. The
prebuilt consumer test runs without a compiler.

## Registration and lifetime

The Blood layouts mirror [OTP's erl_nif.h](https://github.com/erlang/otp/blob/OTP-27.0/erts/emulator/beam/erl_nif.h)
on 64-bit Unix. The generated library targets NIF API 2.17. CI checks the
sizes, offsets and flags against the installed headers in `ci/abi.c`. These
checks belong to development, so applications can build without the headers.

The linker reserves 16 bytes for `pthread_once`, 96 for `ErlNifEntry` and 32
per `ErlNifFunc`. Linux uses a zeroed section and Darwin uses its native once
initializer. `nif_init` checks the sizes and fills the table once per image.
Callback addresses come from Blood's `@c_symbol`. Only addresses of static
string literals outlive registration. No arena-allocated `CStr` is stored.
See the [Blood 0.0.30 FFI guide](https://github.com/anomalyco/blood/blob/v0.0.30/docs/guide/ffi.md).

Blood registers thread-exit hooks in each image. Scheduler threads outlive
module purges, so registration pins the image. Upgrading to changed code keeps
the old library mapped. Library names include a hash of the build inputs
because `dlopen` can return an already mapped image for a known path.

## A call

The outer callback checks arity, validates arguments and locks resources.
Top-level binaries and strings enter the inner export as borrowed byte
slices. Before the VM flattens iodata, an iterative walk checks proper list
tails and counts the bytes against the same 16 MiB budget as the other
arguments in the `bind.Pack` buffer. Encoding and decoding recurse only
through the finite type description. Lists are walked iteratively. Map keys
are sorted before packing. Lengths, tags, numeric ranges and trailing bytes
are checked.

The generated wrappers finish writing each buffer before calling `view_of()`.
The input view lasts only for the inner call and the output view only for
result decoding. Neither buffer is rebound while borrowed. A returned
`[u8]` is copied into an owned vector and packed before its borrow ends.
For a zero-copy result, `nif.SubBinary` carries an argument number and byte
range so the VM can slice the original binary.

An opaque term or local pid travels through Blood as a borrowed selector.
The raw term stays in the call's argument array. The adapter checks the
selector against a mask of eligible arguments before reading the array.
For a sub-binary it checks the offset against the source size, then the
length against the remaining bytes. Only then does it call
`enif_make_sub_binary`. Dynamic atom names go exclusively through
`enif_make_existing_atom_len` with a byte count and UTF-8 encoding.

The user's function runs inside a second `@export` entered through an FFI
call. A trap returns a zero sentinel to the outer callback. That callback
reads the thread's trap code and copies its message before another export
can clear it. It retires interrupted borrows, releases locks, and raises
`{:blood_trap, code, message}`. A normal result is converted while its Blood
buffer is alive. No caller frees a returned pointer.

## Resources

Each module instance owns an array of BEAM resource types in its private
data, released on unload. Each resource carries a slot handle, the address
of its owning image, that image's drop and retirement callbacks and a mutex.
The layout and type names match the v2 resource layout of blood_nif 0.1.0.
An upgrade takes over destruction, while the old image still drops its own
values. An old reference presented to a different image raises
`{:blood_nif, :stale_resource}`.

Calls reject duplicate borrows and acquire locks in address order. Both
read and mutable borrows are serialized. Blood boxes each value as a vector
of one. A trap during a borrow leaves the slot claimed by the trapping
thread. While still holding the lock, the adapter puts an empty vector back
and drops the slot. A cleared drop pointer marks the reference as poisoned.
Subsequent attempts raise `{:blood_nif, :poisoned_resource}`.

Blood's 65,536-slot table reserves slot zero. Exhaustion raises
`{:blood_nif, :too_many_resources}`. The tests keep the first 65,535 handles
live through exhaustion and separately retain 70,000 poisoned handles to
check that retirement recycles slots.

## Compiler versions and memory checking

The derive facts, `bind.Pack`, library ABI and `std.hot` API can change in
any Blood release. An untested version stops the build by default. To
validate a compiler upgrade, update the pin and archive digests together
and run the suite, ABI checks, package consumer and sanitizer scripts.
Prebuilt libraries contain their own Blood runtime.

`BLOOD_NIF_SANITIZE=address` instruments the generated Blood adapters, user
code, Blood runtime and optional C shim. The scripts turn off the VM's
custom allocators, check a deliberate overflow and use known trap leaks as
a positive control for LeakSanitizer.

## Limits

- A stack overflow can kill the VM. See the README for budgeting, iterative
  traversal and scheduler stack sizes. A NIF must not install a process-wide
  signal handler to try to recover.
- A trap skips Blood destructors and can leak memory owned by the call.
- Windows, services in exported signatures, nested resources, resource-backed
  binaries, rescheduling long work and messaging from Blood threads are
  unsupported. Only the user's package is staged, without path dependencies.
