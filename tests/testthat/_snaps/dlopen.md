# `$` and `[[` on a handle refuse a name it does not bind (#107)

    Code
      lib$fx_sum
    Condition
      Error:
      ! The handle binds no `fx_sum`.

# `$` on a handle says why a macro is not bound (#107)

    Code
      lib$ZQ_IN
    Condition
      Error:
      ! The handle binds no `ZQ_IN`: it is a macro given in `defines`, an input to the header, which zuffi does not bind.

