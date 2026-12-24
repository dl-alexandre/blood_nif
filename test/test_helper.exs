# test/asan/asan.sh preloads a sanitizer into this VM. The compilers it starts must not get it.
for name <- ~w(LD_PRELOAD DYLD_INSERT_LIBRARIES), do: System.delete_env(name)
# A VM started by a test has no sanitizer, so it cannot load a sanitized library.
ExUnit.start(exclude: if(BloodNif.Compiler.sanitizer(), do: [:new_vm], else: []))
