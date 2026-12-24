# From a hand-written shim to generated bindings

The current ABI comes from Blood's generated header. The CPU dirty scheduler
runs the whole call. The shim borrows an inspected binary only until return,
checks the byte range and encodes a u64. Invalid arguments raise badarg.
A zero result can also signal a trap, so the shim checks the thread-local
trap code immediately and returns {:error, :blood_trap} on failure.

## Phase 2

Proposed syntax, pending a compiler capability check:

```blood
@derive(nif.Module(name: "Elixir.BloodNif.Hello"))
service Hello {
    @nif.dirty(.Cpu)
    fn count_byte(data: [u8], b: u8) -> u64
}
```

First verify that derive can inspect service methods, preserve annotations and
emit exported functions. Resolve a concrete implementation for each service.
If derive cannot write sibling files, emit a descriptor for a Mix generation
step. Generate needs-free @export wrappers, C adapters, ErlNifFunc entries,
ERL_NIF_INIT and matching Elixir stubs from the same signatures. Compile
against --emit-header to catch ABI drift. Reject duplicate names and arities,
unsupported types and unknown scheduler flags at build time.

Start with borrowed binaries, checked signed and unsigned integers, doubles
and a fixed atom allowlist. Never intern arbitrary input. Translate declared
failures inside Blood to tagged results before crossing the ABI, then encode
{:error, reason} using stable atoms. Map Cpu and Io to the respective dirty
flags. Reserve ordinary schedulers for bounded work. Test generated banana
bindings against the existing suite plus trap, error and concurrency cases.

Next add tuples, lists and maps with depth and size limits. Defer resources
until ownership, cleanup, upgrades and scheduler-thread lifetime are tested.
Review Blood thread exit hooks before permitting hot unload.

## Distribution

macOS arm64 links a static archive into a dynamic-lookup bundle. The Linux
shared-object path is unverified. Test Linux x64 and arm64 for PIC, runtime
dependencies and symbol isolation before publishing. Later ship checksummed
precompiled artifacts keyed by OS, architecture, libc, CPU baseline, NIF ABI
and Blood version, with a source build fallback.
