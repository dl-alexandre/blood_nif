# test/asan/asan.sh preloads a sanitizer into this VM. The compilers it starts must not get it.
for name <- ~w(LD_PRELOAD DYLD_INSERT_LIBRARIES), do: System.delete_env(name)
ExUnit.start()
