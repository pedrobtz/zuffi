# an enum argument takes a name with a class, and refuses a factor (#51)

    Code
      lib$fx_color_next(factor("FX_GREEN"))
    Condition
      Error:
      ! argument `c` is a factor, whose values are codes, not names: convert it with as.character().

