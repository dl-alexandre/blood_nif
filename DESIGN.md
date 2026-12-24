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

Blood boxes the value as a vector of one. When a trap interrupts a borrow, Blood
never gets the vector back and leaves the slot claimed by that thread. The
adapter then calls `bnif_retire_*` on the same thread, still under the lock. It
puts an empty vector in the slot and drops it, which frees the slot.

## Compiler versions

Three things tie blood_nif to a Blood release: the facts a derive can see, the
`bind.Pack` format and the `std.hot` box API. The C compiler catches changes to
the exported functions, and decoding is bounds checked, but a changed format
could still decode to a wrong value. That is why an untested version is refused.
To accept a new one, run the whole suite and the sanitizer scripts with it, then
add it to `@tested_blood` and to `ci/install-blood.sh`.

A prebuilt library contains its Blood runtime, so its users are not affected.

## Memory checking

`BLOOD_NIF_SANITIZE=address` instruments the user's Blood code, the Blood
runtime and the generated C, and makes the C call `malloc` directly. The VM's
own allocators hide errors, so `asan.sh` turns them off. The scripts first check
that they can see a deliberate overflow, and that a trap shows up as a leak.

## Not done

- Windows.
- Surviving a stack overflow. Blood emits no depth check, and recovering would
  need a signal handler for the whole VM, which a NIF must not install.
- Freeing what a trapped call owned. Blood leaves by `longjmp`, past its
  destructors.
- Services: functions with `needs` are refused.
- Resources inside other types, and binaries that borrow from a resource.
- Rescheduling long work with `enif_schedule_nif`, and sending messages from
  Blood threads.
- Path dependencies of your Blood package. Only the package itself is staged.
