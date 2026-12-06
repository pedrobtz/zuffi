# a UniFFI value's errors name its UniFFI type, not a C one (#51)

    Code
      take("string", NA_character_)
    Condition
      Error:
      ! argument 1 (`x`) of `take()` is NA, which UniFFI `string` cannot represent
    Code
      take("string", 1)
    Condition
      Error:
      ! argument 1 (`x`) of `take()` must be a string for UniFFI `string`, not double
    Code
      take("string", factor("a"))
    Condition
      Error:
      ! argument 1 (`x`) of `take()` must be a string for UniFFI `string`, not factor; convert it with as.character()
    Code
      take("sequence<string>", c("a", NA))
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, element 2 is NA, which UniFFI `string` cannot represent
    Code
      take("Color", factor("Red"))
    Condition
      Error:
      ! argument 1 (`x`) of `take()` must be a variant of `Color`, a string, not a factor; convert it with as.character()
    Code
      take("i32", 1.5)
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, field `v` must be an integer for UniFFI `i32`, not double
    Code
      take("u8", 256L)
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, field `v` is 256, outside the range of UniFFI `u8`
    Code
      take("u64", -1)
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, field `v` is outside the range of UniFFI `u64`
    Code
      take("f64", 1L)
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, field `v` must be a double for UniFFI `f64`, not integer
    Code
      take("bool", NA)
    Condition
      Error:
      ! argument 1 (`x`) of `take()`, field `v` is NA, which UniFFI `bool` cannot represent
    Code
      lifted(crate, "sequence<u64>", h("00000001 ffffffffffffffff"))
    Condition
      Error:
      ! the result of `give()`: element 1, a UniFFI `u64`, is a value a double cannot hold exactly; open the library with int64 = "zuint"

