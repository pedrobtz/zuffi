# the module prints its crate, library, contract and what it holds (#51)

    Code
      print(m)
    Output
      <uniffi_module zmock> <path>
      contract: 33
      int64: double
      3 functions:
        pair(p, c)
        scalar_i32(x)
        take(x)
      1 object:
        Thing
          constructors: Thing_new(slot)
          methods: slot()
      1 record: Point
      2 enums: Color, Shape
      2 errors: MathError, ParseError
      1 custom type: Celsius (f64)

