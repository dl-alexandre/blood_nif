# Changelog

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
