# How blood_nif works

## The build

`use BloodNif` builds while the module compiles:

1. Stage a Blood workspace under `_build` with your package, the `nif` package
   from `support/` and two generated ones.
2. `blood map` lists the functions the derives wrote. A small program prints
   what each one describes.
3. `BloodNif.Descriptor` parses that and refuses anything without a faithful
   term.
4. `BloodNif.Codegen` writes `@export` wrappers in Blood, adapters and type
   tables in C, and stubs with docs and specs in Elixir.
5. Blood builds a static library and its header. Clang links both with
   `support/bnif.h`. Calling through Blood's own header turns ABI drift into a
   C error.

The derive describes and does not export, because a Blood 0.0.22 derive cannot
write an `@export`. It also cannot read attributes on a function, which is why
the scheduler is part of the derive's name.

## A call

Top-level binaries and strings are borrowed. C packs every other argument into
one buffer in Blood's `bind.Pack` format, and the wrapper unpacks it. The
wrapper hands its packed result to `bnif_emit` while the buffer is still
alive, so nothing crosses the boundary that must be freed later.

C recursion follows the type and never the term, and recursive types are
refused, so input cannot exhaust the C stack. Decoding checks every length.

After each call the adapter reads the thread's trap record before it trusts the
returned status.

## Lifetime

Blood registers thread-exit hooks inside the library, and scheduler threads
outlive a module purge. The library is therefore pinned at load and never
unmapped. Each upgrade to changed code keeps the previous library in memory.

`dlopen` returns an already mapped image for a known path, so library names
carry a hash of everything that shaped them.

A resource holds a slot handle, the image that owns it and that image's
destructor. The handle table checks type and generation on every use.

## Not done

- Run on Linux. Cross-built x86-64 and arm64 archives contain only relocations
  valid in a shared object, but they have not been linked or loaded.
- Windows.
- Services: functions with `needs` are refused.
- Resources inside other types, and binaries that borrow from a resource.
- Rescheduling long work with `enif_schedule_nif`, and sending messages from
  Blood threads.
- Path dependencies of your Blood package. Only the package itself is staged.
