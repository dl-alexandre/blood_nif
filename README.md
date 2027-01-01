# blood_nif

Write NIFs in [Blood](https://blood-lang.org/) and call them from Elixir.

**Experimental.** Blood is pre-alpha and promises no compatibility before 1.0.
A NIF shares memory with the VM, so a faulty one can crash every process in it.

Source builds use Elixir 1.18 or newer, 64-bit OTP 27 or newer, Blood 0.0.30
and the system linker (`ld`). The generated loader is written in Blood. It
resolves the NIF API in the running VM and needs no C shim or OTP headers.

For a **source build without Clang**, install the LLVM shared library
(`libLLVM`, version 18 or newer). Blood uses it in process for native static
libraries. If Blood cannot [find the library](https://github.com/anomalyco/blood/blob/v0.0.30/compiler/emit/libllvm/locate.blood),
set `BLOOD_LIBLLVM` to its absolute path. If you have pinned a C compiler,
select `libllvm` with `BLOOD_RELEASE_CC`. Without the library Blood falls
back to Clang.

For **arm64** builds on Linux or macOS that use Clang, install
**Clang 18+ or Apple Clang 17+**. On x86-64 the minimum is Clang 16+.
Blood [warns about a compiler bug](https://github.com/anomalyco/blood/blob/v0.0.30/compiler/drive_core/toolchain/link_toolchain.blood#L682-L694)
in upstream Clang 23.1.0 through 23.1.6. For LLVM 23 builds use 23.1.8 or newer.

- Linux needs GNU binutils and the development files for your C library.
  On glibc also install GCC's runtime development files (`crtbeginS.o` and
  `crtendS.o`). On Alpine 3.25 install `gcompat` for Blood and `llvm22-libs`
  for its backend. Point `BLOOD_LIBLLVM` at `/usr/lib/libLLVM.so.22.1`.
- On macOS install Xcode Command Line Tools for the linker and SDK.
- The hand-written `shim:` option and sanitizer suite require Clang and
  `erl_nif.h`. A checksummed prebuilt library needs no compiler.

The compiler version is checked because the derive and packing formats can
change. To try another version, set `BLOOD_NIF_UNTESTED_BLOOD=1` and run your
tests. Rebuild native dependencies when upgrading from 0.1.0.

| Platform | Mix suite on Blood 0.0.30 | Cold build with libLLVM |
|---|---|---|
| macOS arm64 | Passed on OTP 29.1.2, Elixir 1.20.5, Apple Clang 21 | Passed with Clang off the search path |
| Linux arm64, glibc | not yet rerun on 0.0.30 | — |
| Linux arm64, musl | not yet rerun on 0.0.30 | — |
| Linux x86-64, glibc | Passed on glibc 2.44, OTP 29.2.1, Elixir 1.20.5 | Passed on Ubuntu 24.04.5 with LLVM 18.1.3 and no Clang installed |
| Linux x86-64, musl | Passed on Alpine 3.25.1, OTP 28.5.0.10, Elixir 1.20.5 | Passed with LLVM 22.1.8 before installing Clang |

Windows is not supported.

## Installation

Add `blood_nif` to `mix.exs`. It is only needed while compiling:

```elixir
def deps do
  [{:blood_nif, "~> 0.2.0", runtime: false}]
end
```

Then install Blood 0.0.30 from its
[releases](https://github.com/anomalyco/blood/releases/tag/v0.0.30) and put
`blood` on `PATH`. The [changelog](CHANGELOG.md) lists what changed in each
version.

## Quick start

Create `native/stats/package.blood`:

```blood
Package { name: "stats", deps: [Dep { name: "nif" }] }
```

and `native/stats/src/stats.blood`:

```blood
namespace stats

pub enum StatsError { Empty }

/// The mean of a list of numbers.
@derive(nif.Nif)
pub fn mean(xs: [f64]) -> f64 fails { StatsError } {
    if xs.len() == 0 { fail StatsError.Empty }
    let total: f64 = 0.0
    for x in xs { total += x }
    total / xs.len().to_f64()
}
```

Then name the crate in a module:

```elixir
defmodule MyApp.Stats do
  use BloodNif, otp_app: :my_app, crate: "stats"
end

MyApp.Stats.mean([1.0, 2.0])  #=> {:ok, 1.5}
MyApp.Stats.mean([])          #=> {:error, :empty}
```

The functions, their docs and their typespecs come from the Blood source. Mix
rebuilds when a source file is added, changed or removed. `examples/demo` is a
complete project. The `nif` package is supplied during the build, so `blood
check` run directly in your package cannot find it: use `mix compile`.

## Choosing a scheduler

| Derive | Runs on | Use for |
|---|---|---|
| `nif.Nif` | dirty CPU | Anything that computes. The safe default. |
| `nif.NifIo` | dirty I/O | Work that mostly waits. |
| `nif.NifFast` | an ordinary scheduler | Work bounded well under a millisecond. |

## Types

| Blood | Elixir |
|---|---|
| `u8`..`u64`, `i8`..`i64` | integer, checked against the range |
| `f32`, `f64` | float. Integers are refused |
| `bool` | `true`, `false` |
| `str` | UTF-8 binary |
| `[u8]`, `Vec<u8>` | binary. A `[u8]` argument is borrowed for the call. A returned slice is copied |
| `nif.Iodata` | `iodata()` argument. Read the flattened bytes through `.bytes` |
| `nif.SubBinary` | binary result that shares its source where the VM allows |
| `nif.LocalPid` | local pid, checked on input |
| `nif.Term` | any Erlang term, passed through unchanged |
| `nif.ExistingAtom` | existing atom selected by UTF-8 name, returned only |
| `[T]`, `Vec<T>` | list |
| `(A, B)`, `(A, B, C)` | tuple |
| `Option<T>` | value or `nil` |
| `Map<K, V>` with `str` or integer keys | map |
| struct | map with atom keys. Extra keys are ignored |
| enum | `:not_found`, `{:circle, %{radius: 1.0}}` or `{:rect, 1, 2}` |
| `Result<T, E>`, returned only | `{:ok, t}` or `{:error, e}` |
| `()`, returned only | `:ok` |

Structs and enums used in signatures need `@derive(bind.Pack)`. An enum used
only as a failure does not. The only new atoms come from names in your source.

Anything else, including recursive types and functions that are generic or need
services, stops the build with the function and parameter named.

### Working with BEAM values

The five `nif.` types in the table go at the top level of a signature.

Finish using a borrow of a local's inline storage before reassigning that
local, even in another argument to the same call. Blood 0.0.30 rejects a
`view buf<T>` that escapes a lent local. If you build a result in a local
buffer, return owned bytes. To share part of a binary supplied by the
caller, return a `nif.SubBinary`.

```blood
@derive(nif.Nif)
pub fn byte_count(input: nif.Iodata) -> u64 { input.bytes.len() }

@derive(nif.Nif)
pub fn part(data: [u8], offset: u64, length: u64) -> nif.SubBinary {
    nif.SubBinary { argument: 0, offset, length }
}

@derive(nif.Nif)
pub fn choose(a: nif.Term, b: nif.Term, first: bool) -> nif.Term {
    if first { a } else { b }
}

@derive(nif.Nif)
pub fn local(pid: nif.LocalPid) -> nif.LocalPid { pid }

@derive(nif.Nif)
pub fn existing(name: str) -> nif.ExistingAtom {
    nif.ExistingAtom { name: name.clone() }
}
```

- Pass a binary or nested proper lists of bytes and binaries as iodata.
  Invalid bytes, non-binary bitstrings and improper lists raise `ArgumentError`.
  This includes binary tails, so write `[1, <<2>>]` in place of `[1 | <<2>>]`.
  Flattened list bytes count toward the shared 16 MiB input limit.
- `argument` counts from zero across the whole signature. It must select a
  `[u8]`, `Vec<u8>` or `str` input. Offsets and lengths count bytes. A
  zero-length slice at the end is valid. An invalid source or range raises
  `ArgumentError`. The adapter calls `enif_make_sub_binary` without copying the
  data. A small slice can keep a large parent binary alive.
- A returned term or local pid selects an input of the same type from this
  call. The VM owns the values. Blood cannot keep a raw term in a resource.
  Locality does not imply that the process is alive.
- An unknown atom raises `ArgumentError` without interning the name. Embedded
  NUL bytes are significant.

## Errors

- A wrong argument raises `ArgumentError`. So does invalid UTF-8, and more than
  16 MiB of lists, maps and structs in one call. Top-level binaries and strings
  have no such limit.
- `fails { E }` returns `{:ok, value}` or `{:error, reason}`.
- A trap, such as an overflow or a bad index, raises `ErlangError` with
  `{:blood_trap, code, message}`. The VM survives, but memory the call owned can
  leak. Treat a trap as a bug.
- A NaN or infinite result raises `{:blood_nif, :non_finite_float}`.

### Deep recursion

**Stack overflow bypasses trap handling and kills the VM.** Scheduler stacks
are small. In 0.1.0 tests a simple recursive function crashed between 2,000
and 10,000 levels on Linux arm64 and between 10,000 and 20,000 on macOS.
Those depths are not safe limits. If the depth depends on input, use one
of these options:

- Use a loop with your own `Vec` as the stack.
- Give the function a budget. It then traps, which the VM survives:

  ```blood
  @derive(nif.Nif) @budget(max_steps: 20000)
  pub fn walk(nodes: [u32], start: u64) -> u64 { ... }
  ```

  A step is not a call, so test that the limit traps before the stack runs out.
- Start the VM with `+sssdcpu 8192` (and `+sssdio 8192` for `nif.NifIo`), the
  largest stack it allows. The 0.2.0 test runs 500,000 levels in a separate
  VM. A larger stack still has a limit. These flags have no
  effect on `nif.NifFast`.

## Resources

`@derive(nif.Resource)` keeps a value in Blood and gives Erlang a reference:

```blood
@derive(nif.Resource) pub struct Counter { total: u64 }
@derive(nif.Nif) pub fn counter() -> Counter { Counter { total: 0 } }
@derive(nif.Nif) pub fn add(mut c: Counter, n: u64) -> u64 { c.total += n; c.total }
```

Calls on one value run one at a time. The value is freed when the last
reference is collected. Return a resource on its own, not inside another type.

- A trap while a value is borrowed poisons it: later calls raise
  `{:blood_nif, :poisoned_resource}`. Its slot is freed, but the memory it
  owned leaks.
- After a hot upgrade to a changed library, old references raise
  `{:blood_nif, :stale_resource}`.
- Blood has a 65,536-slot resource limit per library. Blood reserves
  slot zero, leaving 65,535 usable slots in a fresh image. A full table raises
  `{:blood_nif, :too_many_resources}`.

## Shipping prebuilt libraries

```elixir
use BloodNif,
  otp_app: :my_app,
  crate: "stats",
  precompiled: [version: "1.0.0", base_url: "https://example.com/releases/v1.0.0"]
```

On each platform, then once with every file collected in `artifacts`:

```sh
export BLOOD_NIF_BUILD=1 MIX_ENV=prod
mix blood_nif.package MyApp.Stats --output artifacts
mix blood_nif.checksum MyApp.Stats --input artifacts
```

Upload the libraries and add `checksum-*.term` to your package's `:files`.
Users then need neither Blood nor Clang. A library that does not match its
checksum stops the build. A platform you did not publish builds from source,
as do versions ending in `-dev`.

Libraries target macOS 15.0 unless `MACOSX_DEPLOYMENT_TARGET` says otherwise.
On Linux set `BLOOD_CPU=generic` and build on the oldest glibc you support.
Check the versioned imports of each build before distributing it.

## Writing the C yourself

With `shim: "shim.c"`, Clang links your C file against Blood's archive and
generated header. You register the functions and write the Elixir stubs.
See `test/native/hello`.

## Development

```sh
mix test
MIX_ENV=prod mix run --no-start ci/no-clang.exs  # cold build with libLLVM
sh test/smoke/smoke.sh   # the hand-written shim from plain Erlang
sh test/asan/asan.sh     # the suite under AddressSanitizer
sh test/asan/leaks.sh    # leaks, on Linux, after asan.sh
sh test/consumer.sh      # the Hex package in a new project
sh ci/release-gate.sh    # what still blocks a release
```

`BLOOD_NIF_SANITIZE=address` builds your own NIF for AddressSanitizer. See
`test/asan/asan.sh` for how to start the VM with it.

[DESIGN.md](DESIGN.md) explains how it works, and
[REVIEW.md](https://github.com/dl-alexandre/blood_nif/blob/main/REVIEW.md)
lists what was reviewed and what is still open.
