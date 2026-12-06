# a character vector with a class or attributes crosses as its strings (#51)

    Code
      lib$fx_hash(factor(s))
    Condition
      Error:
      ! argument 1 (`s`) of `fx_hash()` must be a string, a zuffi_ptr or NULL for C `const char *`, not factor; convert it with as.character()

# arguments are checked before the call, all of them

    Code
      lib$fx_sum3(1L, 2L, 3)
    Condition
      Error:
      ! argument 3 (`c`) of `fx_sum3()` must be an integer for C `int`, not double

