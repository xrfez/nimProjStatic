# Whether the SQLite linked into the program suits PROJ. By default that is
# the one the native build compiled in; with -d:nimProjStaticExternalSqlite the
# program supplies SQLite itself (for instance the amalgamation compiled with
# `{.compile.}`), and PROJ runs on that one. Not part of the public API.

import ./abi

proc sqlite3_threadsafe(): cint {.importc, cdecl.}
proc sqlite3_libversion_number(): cint {.importc, cdecl.}
proc sqlite3_libversion(): cstring {.importc, cdecl.}

const
  MinSqliteVersion* = 3011000
    ## PROJ 9.9.0's minimum: `find_package(SQLite3 3.11 REQUIRED)` in its
    ## CMakeLists.txt, and "at least 3.11 should be used" in
    ## `SQLiteHandle::open` (src/iso19111/factory.cpp).

proc sqliteProblem*(): string =
  ## Why the SQLite linked into this program is unsuitable for PROJ, or "" when
  ## it is fine. PROJ opens its database with `SQLITE_OPEN_FULLMUTEX` and uses
  ## it from many threads, so SQLite must be built thread-safe
  ## (`SQLITE_THREADSAFE=1` or `2`), and it must be 3.11 or newer.
  if sqlite3_threadsafe() == 0:
    result = "the SQLite linked into this program was built with " &
      "SQLITE_THREADSAFE=0, but PROJ uses its database from several threads; " &
      "build it with SQLITE_THREADSAFE=1"
  elif sqlite3_libversion_number() < MinSqliteVersion:
    result = "the SQLite linked into this program is " & $sqlite3_libversion() &
      ", but PROJ " & ProjVersion & " needs 3.11.0 or newer"
