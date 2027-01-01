# Changelog

## 0.2.0 (unreleased)

- Require Blood 0.0.30 for source builds. Rebuild native libraries made
  with earlier compilers. Each supported compiler uses a separate build
  store. On arm64 the Clang backend requires Clang 18+ or Apple Clang 17+.
- Generate `nif_init`, registration and term adapters in Blood. The system
  linker leaves `enif_*` imports for the host BEAM. With libLLVM installed
  the generated build needs no Clang or OTP headers. Hand-written `shim:`
  builds still use both.
- Add `nif.Iodata` arguments, checked `nif.SubBinary` results, local pids,
  opaque term pass-through and existing-atom results. Dynamic names never
  add atoms to the VM.
- Retain trap exceptions, the 16 MiB packed input limit and serialized
  mutable resource borrows. A fresh 65,536-slot table has 65,535 usable
  slots because Blood reserves slot zero. Traps can leak memory and stack
  overflow can still terminate the VM.

## 0.1.0 (2026-12-24)

First release, and experimental. Blood is pre-alpha, and a faulty NIF can crash
the whole VM.

- `use BloodNif` builds a Blood package while the module compiles, and writes
  the functions, docs and typespecs from its source.
- `nif.Nif`, `nif.NifIo` and `nif.NifFast` choose the scheduler.
- `nif.Resource` keeps Blood values behind Erlang references.
- `mix blood_nif.package` and `mix blood_nif.checksum` make checksummed
  prebuilt libraries.
- Needs Blood 0.0.22, clang and Elixir 1.18. Windows is not supported.

Known limits: stack overflow kills the VM, a trap leaks what the call owned, and
a library holds at most 65,536 live resources. See the README.
