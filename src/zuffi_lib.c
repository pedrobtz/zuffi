/* Opening, looking into and closing libraries (design §4.7). The name
   lookup itself is R code (R/dlopen.R); this file opens one candidate at a
   time and reports the path that was actually loaded, whether the loader
   had it loaded already, and what identifies the file now.

   A handle is an external pointer tagged `zuffi_lib`, with no finaliser:
   the garbage collector never unloads a library (D11). ffi_close() clears
   it, and every use checks for that; it gives the loader its reference
   back only for a handle opened with `unload = TRUE`, and otherwise keeps
   it until the process ends (D16). Its protected value, an integer
   vector, counts the owned pointers alive whose free function is in this
   library, and the calls into it on the stack; ffi_close() refuses while
   either is above zero (D11, §4.7, #72). */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE /* dlinfo() and struct link_map */
#endif
#include "zuffi.h"

#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#include <sys/stat.h>
#if defined(__linux__)
#include <link.h>
#endif
#if defined(__APPLE__)
#include <stdint.h>
/* From <mach-o/dyld.h>, which cannot be included after R's headers: its
   DYLD_BOOL enumerators are TRUE and FALSE. */
extern uint32_t _dyld_image_count(void);
extern const char *_dyld_get_image_name(uint32_t image_index);
#endif
#endif

SEXP zuffi_lib_tag = NULL;

void *zuffi_lib_handle(SEXP xp) {
  if (TYPEOF(xp) != EXTPTRSXP || R_ExternalPtrTag(xp) != zuffi_lib_tag)
    zuffi_abort("type", "not a zuffi library handle");
  return R_ExternalPtrAddr(xp);
}

/* The handle's count of live owned pointers; NULL for anything else. No
   allocation and no error: finalisers call it. */
static int *lib_counts(SEXP xp) {
  if (TYPEOF(xp) != EXTPTRSXP || R_ExternalPtrTag(xp) != zuffi_lib_tag)
    return NULL;
  SEXP n = R_ExternalPtrProtected(xp);
  if (TYPEOF(n) != INTSXP || XLENGTH(n) != 2)
    return NULL;
  return INTEGER(n);
}

int *zuffi_lib_owned(SEXP xp) { return lib_counts(xp); }

/* The handle's count of calls into the library on the stack (a callback's
   R code may run inside one); NULL for anything else, such as the NULL
   handle of a callable that belongs to no library. No allocation and no
   error. */
int *zuffi_lib_calls(SEXP xp) {
  int *n = lib_counts(xp);
  return n ? n + 1 : NULL;
}

SEXP zuffi_lib_live(SEXP xp) {
  zuffi_lib_handle(xp);
  int *n = zuffi_lib_owned(xp);
  return Rf_ScalarInteger(n ? *n : 0);
}

SEXP zuffi_lib_active(SEXP xp) {
  zuffi_lib_handle(xp);
  int *n = zuffi_lib_calls(xp);
  return Rf_ScalarInteger(n ? *n : 0);
}

static SEXP utf8_string(const char *s) {
  return Rf_ScalarString(Rf_mkCharCE(s, CE_UTF8));
}

#if defined(_WIN32)
/* UTF-8 to UTF-16, in memory R frees at the end of the .Call. */
static wchar_t *widen(const char *s) {
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, NULL, 0);
  if (n <= 0)
    zuffi_abort("load", "the library name is not valid UTF-8");
  wchar_t *w = (wchar_t *)R_alloc((size_t)n, sizeof(wchar_t));
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, w, n);
  return w;
}

static SEXP narrow(const wchar_t *w) {
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
  if (n <= 0)
    return Rf_ScalarString(NA_STRING);
  char *s = R_alloc((size_t)n, 1);
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s, n, NULL, NULL);
  return utf8_string(s);
}

static SEXP last_error_message(void) {
  DWORD code = GetLastError();
  wchar_t buf[512];
  DWORD n = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
                           NULL, code, 0, buf, 512, NULL);
  while (n > 0 && (buf[n - 1] == L'\r' || buf[n - 1] == L'\n' || buf[n - 1] == L' '))
    buf[--n] = 0;
  if (n == 0) {
    char msg[64];
    snprintf(msg, sizeof msg, "Windows error %lu", (unsigned long)code);
    return utf8_string(msg);
  }
  return narrow(buf);
}
#endif

/* The path of the file a handle came from, as the loader recorded it. */
static SEXP loaded_path(void *handle, const char *given) {
#if defined(_WIN32)
  wchar_t buf[32768];
  DWORD n = GetModuleFileNameW((HMODULE)handle, buf, 32768);
  if (n == 0 || n >= 32768)
    return utf8_string(given);
  return narrow(buf);
#elif defined(__linux__)
  struct link_map *map = NULL;
  if (dlinfo(handle, RTLD_DI_LINKMAP, &map) == 0 && map && map->l_name &&
      map->l_name[0])
    return utf8_string(map->l_name);
  return utf8_string(given);
#elif defined(__APPLE__)
  /* dyld lists its images by path; the one whose handle is ours is the
     file that answered. RTLD_NOLOAD adds a reference, dlclose drops it. */
  uint32_t n = _dyld_image_count();
  for (uint32_t i = 0; i < n; i++) {
    const char *name = _dyld_get_image_name(i);
    if (!name)
      continue;
    void *h = dlopen(name, RTLD_LAZY | RTLD_NOLOAD);
    if (!h)
      continue;
    dlclose(h);
    if (h == handle)
      return utf8_string(name);
  }
  return utf8_string(given);
#else
  return utf8_string(given);
#endif
}

/* Whether the system loader has `name` (UTF-8) loaded already, asked
   without loading it and without changing its count: RTLD_NOLOAD's
   reference is given back at once. A loaded library is what the loader
   returns for the name, whatever the file holds now (#54). */
static int already_loaded(const char *name) {
#if defined(_WIN32)
  wchar_t *w = widen(name);
  for (wchar_t *c = w; *c; c++)
    if (*c == L'/')
      *c = L'\\';
  HMODULE h = NULL;
  return GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, w, &h) != 0;
#else
  void *h = dlopen(name, RTLD_LAZY | RTLD_NOLOAD);
  if (h)
    dlclose(h);
  return h != NULL;
#endif
}

/* What identifies the file at `path` (UTF-8) now, as text: device, file
   number, modification time and size (on Windows the volume, the file ID
   and the last-write time); "" where there is no such file, as for macOS's
   libraries in the dyld shared cache. A rebuilt library differs in at
   least one. */
static SEXP file_identity(const char *path) {
  char buf[192];
#if defined(_WIN32)
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
  if (n <= 0)
    return Rf_mkString("");
  wchar_t *w = (wchar_t *)R_alloc((size_t)n, sizeof(wchar_t));
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, n);
  HANDLE f = CreateFileW(w, FILE_READ_ATTRIBUTES,
                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                         OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (f == INVALID_HANDLE_VALUE)
    return Rf_mkString("");
  BY_HANDLE_FILE_INFORMATION info;
  BOOL ok = GetFileInformationByHandle(f, &info);
  CloseHandle(f);
  if (!ok)
    return Rf_mkString("");
  snprintf(buf, sizeof buf, "%lx:%lx.%lx:%lx.%lx:%lx.%lx",
           (unsigned long)info.dwVolumeSerialNumber, (unsigned long)info.nFileIndexHigh,
           (unsigned long)info.nFileIndexLow, (unsigned long)info.ftLastWriteTime.dwHighDateTime,
           (unsigned long)info.ftLastWriteTime.dwLowDateTime, (unsigned long)info.nFileSizeHigh,
           (unsigned long)info.nFileSizeLow);
#else
  struct stat st;
  if (stat(path, &st) != 0)
    return Rf_mkString("");
#if defined(__APPLE__)
  long nsec = (long)st.st_mtimespec.tv_nsec;
#else
  long nsec = (long)st.st_mtim.tv_nsec;
#endif
  snprintf(buf, sizeof buf, "%llu:%llu:%lld.%09ld:%lld", (unsigned long long)st.st_dev,
           (unsigned long long)st.st_ino, (long long)st.st_mtime, nsec,
           (long long)st.st_size);
#endif
  return Rf_mkString(buf);
}

/* Open one candidate. `as_path` is TRUE for a file the R code found (an
   absolute path), FALSE for a name the system loader searches for: on
   Windows only in the system directories, never the working directory.
   Returns list(handle, path, error, loaded, file): a handle and the loaded
   path, or NULL and the loader's message; whether the loader had the
   library loaded before this call; and the identity of the file asked for
   (file_identity(); the loaded path's for a name the loader searched
   for), which R/dlopen.R compares with the one recorded when the library
   was first mapped. */
SEXP zuffi_dlopen(SEXP name_, SEXP as_path_) {
  if (TYPEOF(name_) != STRSXP || XLENGTH(name_) != 1 ||
      STRING_ELT(name_, 0) == NA_STRING)
    zuffi_abort("type", "the library name must be one string");
  const char *name = Rf_translateCharUTF8(STRING_ELT(name_, 0));
  int as_path = Rf_asLogical(as_path_) == TRUE;
  const char *names[] = {"handle", "path", "error", "loaded", "file", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  int loaded = already_loaded(name);
#if defined(_WIN32)
  DWORD flags = as_path ? (LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)
                        : LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;
  void *handle = (void *)LoadLibraryExW(widen(name), NULL, flags);
  if (!handle) {
    SET_VECTOR_ELT(out, 2, last_error_message());
    UNPROTECT(1);
    return out;
  }
#else
  void *handle = dlopen(name, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    const char *err = dlerror();
    SET_VECTOR_ELT(out, 2, utf8_string(err ? err : "dlopen failed"));
    UNPROTECT(1);
    return out;
  }
#endif
  SEXP live = PROTECT(Rf_allocVector(INTSXP, 2));
  INTEGER(live)[0] = 0;
  INTEGER(live)[1] = 0;
  SEXP xp = PROTECT(R_MakeExternalPtr(handle, zuffi_lib_tag, live));
  SET_VECTOR_ELT(out, 0, xp);
  SEXP path = PROTECT(loaded_path(handle, name));
  SET_VECTOR_ELT(out, 1, path);
  SET_VECTOR_ELT(out, 3, Rf_ScalarLogical(loaded));
  const char *file = name;
  if (!as_path)
    file = STRING_ELT(path, 0) == NA_STRING ? "" : CHAR(STRING_ELT(path, 0));
  SET_VECTOR_ELT(out, 4, file[0] ? file_identity(file) : Rf_mkString(""));
  UNPROTECT(4);
  return out;
}

/* Whether the loader has the library at `path` (the loaded path a handle
   recorded) loaded, without loading it: after an unloading ffi_close(),
   whether another reference keeps it. */
SEXP zuffi_lib_loaded(SEXP path) {
  if (TYPEOF(path) != STRSXP || XLENGTH(path) != 1 || STRING_ELT(path, 0) == NA_STRING)
    zuffi_abort("type", "the library path must be one string");
  return Rf_ScalarLogical(already_loaded(Rf_translateCharUTF8(STRING_ELT(path, 0))));
}

/* The address of a symbol, or NULL if the library has none by that name. */
void *zuffi_symbol(void *handle, const char *name) {
#if defined(_WIN32)
  return (void *)GetProcAddress((HMODULE)handle, name);
#else
  dlerror();
  return dlsym(handle, name);
#endif
}

/* ffi_dlsym(): a borrowed `void *` zuffi_ptr to the symbol, which keeps
   the library reachable (D11). */
SEXP zuffi_dlsym(SEXP lib, SEXP name_, SEXP libenv) {
  void *handle = zuffi_lib_handle(lib);
  if (!handle)
    zuffi_abort("closed", "the library is closed");
  if (TYPEOF(name_) != STRSXP || XLENGTH(name_) != 1 ||
      STRING_ELT(name_, 0) == NA_STRING)
    zuffi_abort("type", "`name` must be one string");
  const char *name = Rf_translateCharUTF8(STRING_ELT(name_, 0));
  void *addr = zuffi_symbol(handle, name);
  if (!addr)
    zuffi_abort("symbol", "the library has no symbol `%s`", name);
  return zuffi_make_ptr(addr, "void", libenv, NA_REAL, R_NilValue);
}

/* Close a handle: it is cleared whatever `unload` says, so that every
   function declared on it raises `closed`. Only with `unload` TRUE does
   the loader get zuffi's reference back, and the library may be unmapped;
   otherwise the reference is kept until the process ends, so that a
   thread, a thread-local destructor or an exit handler of the library
   never finds its code gone (D16). No RTLD_NODELETE and no pinning: a
   reference held is the same on every system. */
SEXP zuffi_dlclose(SEXP lib, SEXP unload) {
  void *handle = zuffi_lib_handle(lib);
  if (!handle)
    zuffi_abort("closed", "the library is already closed");
  int give_back = Rf_asLogical(unload) == TRUE;
  R_ClearExternalPtr(lib);
  if (give_back) {
#if defined(_WIN32)
    FreeLibrary((HMODULE)handle);
#else
    dlclose(handle);
#endif
  }
  return R_NilValue;
}

SEXP zuffi_lib_is_open(SEXP lib) {
  return Rf_ScalarLogical(zuffi_lib_handle(lib) != NULL);
}
