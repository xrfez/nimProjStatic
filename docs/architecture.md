# Architecture

For who changes the code. What a user may rely on is in [limits.md](limits.md) and
[the API reference](api.md).

## Modules and layers

All paths are below `src/`. `nimProjStatic.nim` imports and re-exports the public modules.

| Layer | Module | Holds |
|---|---|---|
| public | `nimProjStatic/errors` | the exception types |
| public | `nimProjStatic/context` | `newProjContext`, grid directories, versions |
| public | `nimProjStatic/crs` | `newCrs`, axes, WKT, comparison |
| public | `nimProjStatic/transform` | `Transformer`, `Outcome`, the reports, `LonLatBox` |
| public | `nimProjStatic/catalog` | `crsCatalog`, `findCrs` |
| public | `nimProjStatic/identify` | `getEpsgMatches` |
| public | `nimProjStatic/factors` | `scaleFactors` |
| public | `nimProjStatic/geodesic` | `geodesic`, `geodesicPoint`, `geodesicArea` |
| private | `private/box` | `LonLatBox` and geographic box operations |
| private | `private/core` | the handle types and their hooks, PROJ errors to exceptions, file access |
| private | `private/abi` | the raw binding of `proj.h` and the link flags |
| private | `private/abiidentify` | the raw binding of `proj_identify` and what its fallback needs |
| private | `private/abigeodesy` | the raw binding of what puts a projected CRS together from its parts, and of the geodesic functions |
| private | `private/nativebuild` | finds or builds the native libraries, at compile time |
| private | `private/sqlitecheck` | checks a SQLite that the program supplies |
| private | `private/gridcheck` | whether a grid file is whole, asked before PROJ gets it |
| build | `native/build.sh` | builds PROJ and what it uses, or downloads the finished archive |
| build | `native/windows-*.cpp` | replace what GNU ld cannot link soundly: parts of Zig's C++ runtime, and functions that Nim's GCC would take from another C runtime |
| build | `native/fetch.nims` | downloads the finished archive on a Windows computer |

The `private/` paths are inside `nimProjStatic/`. They are not exported and not documented in
the API reference. Public modules re-export types from `core`, and `crs` re-exports `isNil`.

## Who owns what, and on which thread

- `CtxRef` is a `ref` to the object that owns one `PJ_CONTEXT`. It records the thread that made
  it. `ProjContext` holds one `CtxRef` and cannot be copied.
- A `Crs` is a `ref` to a `CrsObj`: a `CtxRef` and one `PJ`. Copies share it.
- A `Transformer` owns its operation (`OpHandle`: a `CtxRef` and a `PJ`), the two CRS as
  given, the two normalized CRS, and a `ref TransformState` that the transform calls update.
  It cannot be copied.

Each destructor destroys its `PJ` first and then drops its `CtxRef`. So the `PJ_CONTEXT` goes
after the last object made with it. Keep that order in any new handle.

Every public call checks the thread through `core` (`checkThread`, `state`, `pj`, `ctxOf`, or
`ctxChecked` in `transform`). A new public call must do the same. Using a default or
moved-from object raises `AssertionDefect` by an explicit `raise`, so `-d:danger` keeps it; the
exceptions for a `Crs` are in the `errors` module.

PROJ's log messages go into the context (`onLog`). `failure` puts them into the exception.
Clear the log after a call that succeeded. `track` raises the log level around `proj_trans`,
because PROJ names there the operation it switches to.

## The embedded database

The native build puts `proj.db` and PROJ's init files inside `libproj.a`. `openDatabase` sets
the database path to the embedded one explicitly, so PROJ never searches for one. It passes an
empty in-memory database as the auxiliary one, so PROJ does not read `PROJ_AUX_DB`. Adding a
grid directory opens the database again, which drops PROJ's cache of which grids exist. A full
search that runs after a directory was added opens it twice more: `withGridDirs` gives the
search the directories its transformer was made with, then puts all of them back.

## How file access is closed off

`newContextState` gives PROJ its own file callbacks before anything can be opened. They open
only:

- a bare name compiled into the library;
- an absolute path below a grid directory, with no `.` or `..` part, not named `proj.ini`, and
  still below a grid directory once links are resolved.

The callbacks never write, create or remove. PROJ's search paths are the grid directories,
without the separators their names end with (PROJ adds one itself). Its user directory is set to
one that does not exist, and network access is off. SQLite does not use these callbacks: it reads
the embedded database from memory.

## The native build at compile time

`private/abi` calls `resolveNative` in a `const`. That runs `native/build.sh` with `gorgeEx`
to find the build folder, and runs it again to build when the folder holds no finished build.
On a Windows computer it checks the folders itself and runs `native/fetch.nims` instead.
The link flags name the libraries in that folder. `nim check` and nimsuggest run no script.
[The native build](native-build.md) has the folders, the stamp, the lock and the pins.

## Running the tests

`nim test` runs them all. One or more files:

```sh
nim c --skipParentCfg -r --hints:off -o:tests/bin/tester tests/tester.nim tgrids tcrs
```

Several files are compiled and run at a time. The default number of jobs is half the cores,
fewer when /proc/meminfo shows too little memory for so many. `--jobs:N` sets another number.
Arguments such as `-d:release` go to the compiler. The runner prints one line for each
file as it ends, and the end of the output of one that fails; every log is in
`tests/bin/cache`. The comment at the top of `tests/tester.nim` has the other options.

A second checkout does not need its own native build. Link the finished one; do not copy it:

```sh
ln -s /path/to/other/checkout/build build
```

Builds with different pinned sources rebuild such a folder in turn: see
[one build for several projects](native-build.md#one-build-for-several-projects).

Besides the tests of the library there are guard tests: `tpages` (the pages and their
examples), `tapidoc` (API reference generation), `tformat` (nph), `tcontainer`, `tpackage`
and `tbuildscript`. Each `tests/reject/r*.nim` must fail to compile with the text after
`## Expect:`.

## What the runner's decoys prove

`tests/tester.nim` runs each test in a decoy folder that is also `PROJ_DATA` and `PROJ_LIB`. It
holds a garbage `proj.db`, a `proj.ini` that turns the network and "only best" on, and a grid.
`PROJ_AUX_DB` names the garbage database, and `PROJ_NETWORK` and `PROJ_ONLY_BEST_DEFAULT` are
on. So a test that passes there did not depend on any of them being read: a read would fail a
context or change a result. On Linux the runner also checks with `ldd` that no test program
loads a PROJ, SQLite or libtiff shared library.

The decoys do not show that no other file is opened. That was checked by tracing file calls:
see [what a program gets](limits.md#what-a-program-gets).
