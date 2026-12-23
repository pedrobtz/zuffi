# The ABI checksum generator (design §8, roadmap Stage 3). Run from the
# package root as `Rscript tools/abi-gen.R`; it rewrites the files below,
# which are checked in, so neither a leg nor CRAN runs it:
#
#   src/fixture/zuffi_abi.h         by-value struct types and prototypes
#   src/fixture/zuffi_abi.c         the callees, included by the fixture
#   src/fixture/zuffi_abi_oracle.c  direct calls, included by zuffi_test.c
#   tests/testthat/helper-abi.R     the same signatures and values for R
#
# Each callee folds every argument it received, member by member, into an
# FNV-1a checksum. The test calls it through libffi in the fixture library
# and compares with the checksum the leg's compiler computes calling it
# directly in zuffi's own object, on the same literal values. Signatures
# mix integers, doubles and by-value structs of every size class, past the
# register count of each target (x86-64 SysV: 6 integer, 8 vector; Win64:
# 4; AArch64: 8 and 8).
#
# fx_abi_255 takes 255 `int32_t`, the most a call may have (design §4.2),
# and folds them in order, so that a call at the limit is compared with the
# direct call on 1 to 255 (#82).
#
# The values are seeded, so the files change only when this script does.
# tests/testthat/test-abi.R checks that they are what this script writes.

abi_structs <- list(
  s1 = c(a = "int8_t"),
  s2 = c(a = "int16_t"),
  s3 = c(a = "uint8_t", b = "uint8_t", c = "uint8_t"),
  s4f = c(a = "float"),
  s5 = c(a = "uint8_t[5]"),
  s6 = c(a = "int16_t", b = "int16_t", c = "int16_t"),
  s8i = c(a = "int32_t", b = "int32_t"),
  s8f = c(a = "float", b = "float"),
  s8m = c(a = "int32_t", b = "float"),
  s12f = c(a = "float", b = "float", c = "float"),
  s12i = c(a = "int32_t", b = "int32_t", c = "int32_t"),
  s16i = c(a = "int64_t", b = "int64_t"),
  s16d = c(a = "double", b = "double"),
  s16m = c(a = "double", b = "int64_t"),
  s16p = c(a = "int8_t", b = "double"),
  s16f = c(a = "float", b = "float", c = "float", d = "float"),
  s20 = c(a = "int32_t[5]"),
  s24d = c(a = "double", b = "double", c = "double"),
  s32d = c(a = "double", b = "double", c = "double", d = "double"),
  s32i = c(a = "int64_t", b = "int64_t", c = "int64_t", d = "int64_t"),
  snest = c(a = "fx_abi_s8f", b = "double"),
  snest3 = c(a = "uint8_t", b = "fx_abi_s3", c = "int16_t")
)

abi_scalars <- c("int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint32_t", "float", "double")

ctype <- function(cls) paste0("fx_abi_", cls)

# Members as a flat list of (C access path, scalar type).
flat_members <- function(cls, prefix) {
  out <- list()
  fields <- abi_structs[[cls]]
  for (f in names(fields)) {
    t <- fields[[f]]
    path <- paste0(prefix, ".", f)
    if (startsWith(t, "fx_abi_")) {
      out <- c(out, flat_members(sub("^fx_abi_", "", t), path))
    } else if (grepl("\\[", t)) {
      n <- as.integer(sub(".*\\[([0-9]+)\\]", "\\1", t))
      base <- sub("\\[.*", "", t)
      for (i in seq_len(n)) out <- c(out, list(list(path = sprintf("%s[%d]", path, i - 1), type = base)))
    } else {
      out <- c(out, list(list(path = path, type = t)))
    }
  }
  out
}

# A value of a scalar type, as C literal text and R literal text. Every one
# is exact in both languages: integers within 2^53, floats with few
# significant bits, doubles as hexadecimal literals built by hand.
scalar_value <- function(type) {
  switch(type,
    int8_t = { v <- sample(-100:100, 1); list(c = sprintf("%d", v), r = sprintf("%dL", v)) },
    int16_t = { v <- sample(-30000:30000, 1); list(c = sprintf("%d", v), r = sprintf("%dL", v)) },
    int32_t = { v <- as.integer(floor(stats::runif(1, -2e9, 2e9))); list(c = sprintf("%d", v), r = sprintf("%dL", v)) },
    uint8_t = { v <- sample(0:255, 1); list(c = sprintf("%d", v), r = sprintf("%dL", v)) },
    uint32_t = { v <- floor(stats::runif(1, 0, 4294967295)); list(c = sprintf("%.0fu", v), r = sprintf("%.0f", v)) },
    int64_t = {
      v <- floor(stats::runif(1, -2^52, 2^52))
      list(c = sprintf("INT64_C(%.0f)", v), r = sprintf("%.0f", v))
    },
    float = { v <- sample(-4000:4000, 1) / 8; list(c = sprintf("%.3ff", v), r = sprintf("%.3f", v)) },
    double = {
      # a 53-bit significand and a binary exponent, written in hex by
      # hand: runif() and integer arithmetic only, so every platform's
      # libm and printf("%a") give the same text
      m <- 2^52 + floor(stats::runif(1) * 2^52)
      hi <- floor(m / 2^28)
      h <- sprintf(
        "%s0x%X%07Xp%d", if (stats::runif(1) < 0.5) "-" else "",
        as.integer(hi), as.integer(m - hi * 2^28), sample(-120:20, 1)
      )
      list(c = h, r = h)
    }
  )
}

# The R value of a struct argument: a named list, nested as the struct is.
struct_value <- function(cls) {
  fields <- abi_structs[[cls]]
  r <- character()
  members <- list()
  for (f in names(fields)) {
    t <- fields[[f]]
    if (startsWith(t, "fx_abi_")) {
      v <- struct_value(sub("^fx_abi_", "", t))
      r <- c(r, sprintf("%s = %s", f, v$r))
      members <- c(members, v$members)
    } else if (grepl("\\[", t)) {
      n <- as.integer(sub(".*\\[([0-9]+)\\]", "\\1", t))
      base <- sub("\\[.*", "", t)
      vs <- replicate(n, scalar_value(base), simplify = FALSE)
      r <- c(r, sprintf("%s = c(%s)", f, paste(vapply(vs, `[[`, "", "r"), collapse = ", ")))
      members <- c(members, lapply(vs, `[[`, "c"))
    } else {
      v <- scalar_value(t)
      r <- c(r, sprintf("%s = %s", f, v$r))
      members <- c(members, list(v$c))
    }
  }
  list(r = sprintf("list(%s)", paste(r, collapse = ", ")), members = members)
}

# The C initialiser of a struct value, from its flat member literals.
c_initialiser <- function(cls, members) {
  i <- 0
  build <- function(cls) {
    fields <- abi_structs[[cls]]
    parts <- character()
    for (f in names(fields)) {
      t <- fields[[f]]
      if (startsWith(t, "fx_abi_")) {
        parts <- c(parts, build(sub("^fx_abi_", "", t)))
      } else if (grepl("\\[", t)) {
        n <- as.integer(sub(".*\\[([0-9]+)\\]", "\\1", t))
        vals <- vapply(seq_len(n), function(k) members[[i + k]], "")
        i <<- i + n
        parts <- c(parts, sprintf("{%s}", paste(vals, collapse = ", ")))
      } else {
        i <<- i + 1
        parts <- c(parts, members[[i]])
      }
    }
    sprintf("{%s}", paste(parts, collapse = ", "))
  }
  build(cls)
}

fold_line <- function(path, type) {
  switch(type,
    float = sprintf("  h = fx_fold_f(h, %s);", path),
    double = sprintf("  h = fx_fold_d(h, %s);", path),
    uint8_t = , uint32_t = sprintf("  h = fx_fold(h, (uint64_t)%s);", path),
    sprintf("  h = fx_fold(h, (uint64_t)(int64_t)%s);", path)
  )
}

generate_abi <- function(root = ".") {
  set.seed(20261203)
  classes <- names(abi_structs)
  nsig <- 32
  sigs <- vector("list", nsig)
  for (k in seq_len(nsig)) {
    n <- if (k <= 8) sample(12:18, 1) else sample(1:10, 1)
    pool <- c(abi_scalars, classes)
    types <- sample(pool, n, replace = TRUE)
    # every struct class in at least one signature, two in the long ones
    types[1] <- classes[(k - 1) %% length(classes) + 1]
    if (k <= 8 && n > 3) types[n] <- classes[(k + 10) %% length(classes) + 1]
    sigs[[k]] <- sample(types)
  }
  # values for every argument of every signature
  vals <- lapply(sigs, function(types) {
    lapply(types, function(t) {
      if (t %in% classes) {
        v <- struct_value(t)
        list(type = t, struct = TRUE, r = v$r, c = c_initialiser(t, v$members))
      } else {
        v <- scalar_value(t)
        list(type = t, struct = FALSE, r = v$r, c = v$c)
      }
    })
  })
  echo_vals <- lapply(classes, function(cls) {
    v <- struct_value(cls)
    list(r = v$r, c = c_initialiser(cls, v$members))
  })

  header <- "/* Generated by tools/abi-gen.R; do not edit by hand. */"
  # zuffi_abi.h
  h <- c(header, "#ifndef ZUFFI_ABI_H", "#define ZUFFI_ABI_H", "",
    "#include \"zuffi_abi_types.h\"", "")
  # zuffi_abi_types.h: plain C that ffi_cdef() reads as well
  ht <- c(header)
  for (cls in classes) {
    fields <- abi_structs[[cls]]
    decl <- vapply(names(fields), function(f) {
      t <- fields[[f]]
      if (grepl("\\[", t)) {
        sprintf("%s %s%s;", sub("\\[.*", "", t), f, sub("^[^[]*", "", t))
      } else {
        sprintf("%s %s;", t, f)
      }
    }, "")
    ht <- c(ht, sprintf("typedef struct %s { %s } %s;", ctype(cls), paste(decl, collapse = " "), ctype(cls)))
  }
  proto <- function(k) {
    args <- vapply(seq_along(sigs[[k]]), function(i) {
      t <- sigs[[k]][[i]]
      sprintf("%s a%d", if (t %in% classes) ctype(t) else t, i)
    }, "")
    sprintf("FX_API uint32_t fx_abi_%d(%s)", k, paste(args, collapse = ", "))
  }
  for (k in seq_len(nsig)) h <- c(h, paste0(proto(k), ";"))
  proto255 <- sprintf(
    "FX_API uint32_t fx_abi_255(%s)",
    paste(sprintf("int32_t a%d", 1:255), collapse = ", ")
  )
  h <- c(h, paste0(proto255, ";"))
  for (cls in classes) {
    h <- c(h, sprintf("FX_API %s fx_abi_ret_%s(int32_t seed);", ctype(cls), cls))
    h <- c(h, sprintf("FX_API %s fx_abi_echo_%s(%s x, int32_t k);", ctype(cls), cls, ctype(cls)))
  }
  # The compiler's layout of each struct: size, alignment, member offsets.
  h <- c(h, "#define FX_ABI_LAYOUT_ROWS \\")
  for (cls in classes) {
    h <- c(h, sprintf("  {\"%s\", sizeof(%s), _Alignof(%s), 0}, \\", ctype(cls), ctype(cls), ctype(cls)))
  }
  h <- c(h, "", "#define FX_ABI_OFFSET_ROWS \\")
  for (cls in classes) {
    for (f in names(abi_structs[[cls]])) {
      h <- c(h, sprintf("  {\"%s\", \"%s\", offsetof(%s, %s)}, \\", ctype(cls), f, ctype(cls), f))
    }
  }
  h <- c(h, "")

  h <- c(h, "", "#endif")

  # zuffi_abi.c
  cc <- c(header, "/* Included by zuffi_fixture.c. */", "")
  cc <- c(cc,
    "static uint32_t fx_fold(uint32_t h, uint64_t v) {",
    "  for (int i = 0; i < 8; i++) {",
    "    h ^= (uint32_t)((v >> (8 * i)) & 0xFF);",
    "    h *= 16777619u;",
    "  }",
    "  return h;",
    "}",
    "static uint32_t fx_fold_d(uint32_t h, double d) {",
    "  uint64_t u;",
    "  memcpy(&u, &d, 8);",
    "  return fx_fold(h, u);",
    "}",
    "static uint32_t fx_fold_f(uint32_t h, float f) {",
    "  uint32_t u;",
    "  memcpy(&u, &f, 4);",
    "  return fx_fold(h, (uint64_t)u);",
    "}",
    ""
  )
  for (k in seq_len(nsig)) {
    cc <- c(cc, paste0(proto(k), " {"), "  uint32_t h = 2166136261u;", "  fx_calls++;")
    for (i in seq_along(sigs[[k]])) {
      t <- sigs[[k]][[i]]
      if (t %in% classes) {
        for (m in flat_members(t, sprintf("a%d", i))) cc <- c(cc, fold_line(m$path, m$type))
      } else {
        cc <- c(cc, fold_line(sprintf("a%d", i), t))
      }
    }
    cc <- c(cc, "  return h;", "}", "")
  }
  cc <- c(cc, paste0(proto255, " {"), "  uint32_t h = 2166136261u;", "  fx_calls++;",
    vapply(1:255, function(i) fold_line(sprintf("a%d", i), "int32_t"), ""),
    "  return h;", "}", ""
  )
  # Results by value: member j of the flat list from the seed, in range for
  # its type; echo adds k to every member.
  member_from_seed <- function(type, j) {
    switch(type,
      float = sprintf("(float)(seed + %d) + 0.25f", j),
      double = sprintf("(double)seed * %d.5 + 0.125", j),
      int8_t = sprintf("(int8_t)((seed + %d) %% 100)", j),
      uint8_t = sprintf("(uint8_t)((seed + %d) %% 200)", j),
      int16_t = sprintf("(int16_t)((seed * 3 + %d) %% 30000)", j),
      int32_t = sprintf("(int32_t)(seed * 7 + %d)", j),
      int64_t = sprintf("(int64_t)seed * 1000003 + %d", j),
      stop(type)
    )
  }
  for (cls in classes) {
    ms <- flat_members(cls, "r")
    cc <- c(cc, sprintf("FX_API %s fx_abi_ret_%s(int32_t seed) {", ctype(cls), cls),
      sprintf("  %s r;", ctype(cls)), "  memset(&r, 0, sizeof r);", "  fx_calls++;")
    for (j in seq_along(ms)) cc <- c(cc, sprintf("  %s = %s;", ms[[j]]$path, member_from_seed(ms[[j]]$type, j)))
    cc <- c(cc, "  return r;", "}", "")
    ms <- flat_members(cls, "x")
    cc <- c(cc, sprintf("FX_API %s fx_abi_echo_%s(%s x, int32_t k) {", ctype(cls), cls, ctype(cls)),
      "  fx_calls++;")
    for (m in ms) {
      cc <- c(cc, if (m$type %in% c("float", "double")) {
        sprintf("  %s = %s + (%s)k;", m$path, m$path, m$type)
      } else {
        sprintf("  %s = (%s)(%s + k);", m$path, m$type, m$path)
      })
    }
    cc <- c(cc, "  return x;", "}", "")
  }

  # zuffi_abi_oracle.c
  o <- c(header, "/* Included by zuffi_test.c: the direct calls the libffi calls are",
    "   compared with. */", "")
  o <- c(o, "SEXP zuffi_test_abi(SEXP k_) {", "  int k = Rf_asInteger(k_);", "  uint32_t h = 0;",
    "  switch (k) {")
  for (k in seq_len(nsig)) {
    lits <- vapply(seq_along(vals[[k]]), function(i) {
      v <- vals[[k]][[i]]
      if (v$struct) sprintf("(%s)%s", ctype(v$type), v$c) else sprintf("(%s)%s", v$type, v$c)
    }, "")
    o <- c(o, sprintf("  case %d: h = fx_abi_%d(%s); break;", k, k, paste(lits, collapse = ", ")))
  }
  o <- c(o, "  default: Rf_error(\"no ABI signature %d\", k);", "  }",
    "  return Rf_ScalarReal((double)h);", "}", "")
  o <- c(o, "SEXP zuffi_test_abi_255(void) {",
    sprintf("  return Rf_ScalarReal((double)fx_abi_255(%s));", paste(1:255, collapse = ", ")),
    "}", ""
  )
  # results as the flat member values, doubles (every value is exact)
  o <- c(o, "static SEXP fx_abi_members(int n, const double *v) {",
    "  SEXP out = PROTECT(Rf_allocVector(REALSXP, n));",
    "  for (int i = 0; i < n; i++) REAL(out)[i] = v[i];",
    "  UNPROTECT(1);", "  return out;", "}", "")
  o <- c(o, "SEXP zuffi_test_abi_ret(SEXP cls_, SEXP seed_, SEXP echo_) {",
    "  int cls = Rf_asInteger(cls_), seed = Rf_asInteger(seed_), echo = Rf_asLogical(echo_);",
    "  double v[32];", "  switch (cls) {")
  for (j in seq_along(classes)) {
    cls <- classes[[j]]
    ms <- flat_members(cls, "r")
    o <- c(o, sprintf("  case %d: {", j),
      sprintf("    %s r = echo ? fx_abi_echo_%s((%s)%s, seed) : fx_abi_ret_%s(seed);",
        ctype(cls), cls, ctype(cls), echo_vals[[j]]$c, cls))
    for (i in seq_along(ms)) o <- c(o, sprintf("    v[%d] = (double)%s;", i - 1, ms[[i]]$path))
    o <- c(o, sprintf("    return fx_abi_members(%d, v);", length(ms)), "  }")
  }
  o <- c(o, "  default: Rf_error(\"no ABI struct %d\", cls);", "  }", "  return R_NilValue;", "}", "")
  # helper-abi.R
  r <- c("# Generated by tools/abi-gen.R; do not edit by hand.", "",
    "# The by-value struct classes: name and fields, as declared in C.",
    "abi_structs <- list(")
  r <- c(r, paste0(vapply(classes, function(cls) {
    f <- abi_structs[[cls]]
    sprintf("  %s = c(%s)", ctype(cls), paste(sprintf("%s = \"%s\"", names(f), f), collapse = ", "))
  }, ""), collapse = ",\n"), ")", "")
  r <- c(r, "# Each signature's argument types and the values the oracle passes.",
    "abi_signatures <- list(")
  r <- c(r, paste0(vapply(seq_len(nsig), function(k) {
    types <- vapply(vals[[k]], function(v) if (v$struct) ctype(v$type) else v$type, "")
    rv <- vapply(vals[[k]], `[[`, "", "r")
    sprintf("  list(\n    types = c(%s),\n    values = list(%s)\n  )",
      paste(sprintf("\"%s\"", types), collapse = ", "), paste(rv, collapse = ", "))
  }, ""), collapse = ",\n"), ")", "")
  r <- c(r, "# The value each echo oracle passes, per struct class, in order.",
    "abi_echo_values <- list(")
  r <- c(r, paste0(vapply(seq_along(classes), function(j) {
    sprintf("  %s = %s", ctype(classes[[j]]), echo_vals[[j]]$r)
  }, ""), collapse = ",\n"), ")")

  files <- list(
    "src/fixture/zuffi_abi.h" = h,
    "src/fixture/zuffi_abi_types.h" = ht,
    "src/fixture/zuffi_abi.c" = cc,
    "src/fixture/zuffi_abi_oracle.c" = o,
    "tests/testthat/helper-abi.R" = r
  )
  for (f in names(files)) writeLines(files[[f]], file.path(root, f))
  invisible(names(files))
}

if (sys.nframe() == 0L) {
  generate_abi(".")
}
