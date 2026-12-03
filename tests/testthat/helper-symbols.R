# Reading the built shared object's symbol tables (test-symbols.R).

zuffi_object <- function() {
  getLoadedDLLs()[["zuffi"]][["path"]]
}

tool_lines <- function(tool, args) {
  path <- Sys.which(tool)
  if (!nzchar(path)) {
    skip(paste(tool, "is not on the PATH"))
  }
  suppressWarnings(system2(path, args, stdout = TRUE, stderr = FALSE))
}

exported_symbols <- function(file) {
  if (.Platform$OS.type == "windows") {
    out <- tool_lines("objdump", c("-p", shQuote(file)))
    # the export table's name list: "[ordinal] name" lines after its header
    start <- grep("^\\[Ordinal/Name Pointer\\] Table", out)
    if (!length(start)) {
      return(character())
    }
    # older binutils print "[   0] name", newer "+base[   1]  0000 name"
    # The table ends at the first blank line; the base relocations after it
    # have "[n]"-like rows of their own.
    rows <- out[(start[[1]] + 1):length(out)]
    end <- which(!nzchar(trimws(rows)))
    if (length(end)) rows <- rows[seq_len(end[[1]] - 1)]
    rows <- rows[grepl("\\[\\s*[0-9]+\\]", rows)]
    return(sub("^.*\\s", "", trimws(rows)))
  }
  args <- if (Sys.info()[["sysname"]] == "Darwin") c("-gU", "-j") else c("-D", "--defined-only")
  out <- tool_lines("nm", c(args, shQuote(file)))
  out <- sub("^.* ", "", trimws(out))
  sub("^_", "", out[nzchar(out)])
}

undefined_symbols <- function(file) {
  args <- if (Sys.info()[["sysname"]] == "Darwin") c("-u", "-j") else c("-u")
  out <- tool_lines("nm", c(args, shQuote(file)))
  out <- sub("^.* ", "", trimws(out))
  out <- sub("@.*$", "", out)
  if (Sys.info()[["sysname"]] == "Darwin") out <- sub("^_", "", out)
  out[nzchar(out)]
}

# TRUE when the object carries a coverage runtime (gcov or LLVM's profile
# runtime): it then exports that runtime's symbols and links the console
# streams and exit() on its own account, not zuffi's.
coverage_instrumented <- function(file) {
  args <- if (.Platform$OS.type == "windows") c("-t", shQuote(file)) else shQuote(file)
  out <- tool_lines(if (.Platform$OS.type == "windows") "objdump" else "nm", args)
  any(grepl("__gcov_|__llvm_profile_", out))
}
