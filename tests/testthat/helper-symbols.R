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
    rows <- out[(start + 1):length(out)]
    rows <- rows[grepl("^\\s*\\[\\s*[0-9]+\\]", rows)]
    return(sub("^\\s*\\[\\s*[0-9]+\\]\\s*", "", rows))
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
