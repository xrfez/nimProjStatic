# Changelog

## Unreleased

- `transformBounds` and `inverseBounds` estimate the transformed extent of a map rectangle
  and record the sampled operations and their accuracy in `lastOutcome`.

- `geodesicArea` measures the area and perimeter of a ring on the ellipsoid of a geographic CRS.
- Native recipe 9 adds MinGW GCC and llvm-mingw Clang linking on Windows x86-64,
  including with Nim's bundled GCC 11.1. The Windows source build needs LLVM tools
  and bundles Zig's C++ runtime in `libproj.a`. The build also accepts Debian's
  `llvm-objcopy-14` and `llvm-nm-14`. `libproj.a` has no native thread-local storage,
  which GNU ld before 2.44 (Nim's GCC 11.1 has 2.36.1) breaks, and no longer takes `sscanf`
  and `swprintf` from `msvcrt.dll` with that GCC. Build folders of an
  older recipe need one rebuild.
- On Windows, in a program linked by a MinGW GCC made for `msvcrt.dll`, such as Nim's GCC 11.1,
  Nim, PROJ and the thread library take their streams, heap and threads from UCRT alone. Before,
  `echo` crashed in every program with PROJ. The package uses the static winpthreads archive and
  lets GCC select its support libraries. Other C and C++ libraries of the program must be linked
  above `import nimProjStatic`, or the program can hang:
  [the guide](docs/guide/windows.md#c-and-c-libraries-with-mingw-gcc) shows how.
- On a Windows computer the first compile runs no `sh`. It downloads the finished library with
  the `curl`, `tar` and `certutil` of Windows 10 (version 1803 or newer), or stops and says
  what to do. No library of recipe 9 is published yet, so build it on Linux or WSL and pass
  `-d:nimProjStaticDir`. An incomplete folder named that way stops the compile there.
- `newTransformer` raises `ProjOperationError` naming the method when PROJ can compute none
  of the operations it found, as for EPSG:2985. Before, the transformer was made and every
  point failed with `No inverse operation`.
- Build and run on macOS 11 or newer with Apple silicon or Intel. Native builds use
  `build/macos-aarch64` and `build/macos-x86_64`, respectively.
- `ctx.newTransformer(source, target)` takes two `Crs` as well as two texts. Both must belong
  to `ctx`.
- Breaking: `heightUntransformed` counts successful points with nonzero z from a CRS with
  heights or geocentric XYZ into a CRS with neither if the operation moves the point or is
  a ballpark. Counted points make `isClean` false. GPS heights can still pass through a
  map projection cleanly when PROJ uses only conversions and null steps.
- A lone conversion between two CRS without an added datum shift (`+towgs84`, `+nadgrids`,
  TOWGS84) reports 0.0 m when PROJ gives no accuracy.
- Compile with `-d:nimProjStaticFromSource` to require a source build, including over a
  finished archive marked `PREBUILT`.
- When PROJ rejects bare digits, the CRS error keeps PROJ's reason and suggests `EPSG:N`.
- Bundled versions are PROJ 9.9.1, EPSG v13.108 (2026-11-30), SQLite 3.55.0,
  zlib 1.4 and libtiff 4.7.2. The new EPSG dataset adds CRSs such as EPSG:23914
  (NATRF2022e2020 / UTM zone 14N) and updates the available operations.
  PROJ fixes axis handling for engineering and derived projected CRSs and operation selection
  between compound CRSs with the same vertical datum and different units. The zlib, libtiff
  and PROJ updates fix memory errors when reading damaged or hostile files.
- Fixed: a Linux shared library (`--app:lib`) that used PROJ at module level, such as
  `let ctx = newProjContext()`, killed the program that loaded it (SIGSEGV).
- Native recipe 6 fixes linker errors for the embedded database in Linux PIE executables and shared libraries.
- `build.sh` also installs PROJ's `geodesic.h`. A PROJ build made by an earlier version
  is built anew once, at the next compile, also in a folder named with `-d:nimProjStaticDir`. With
  `-d:nimProjStaticNoAutoBuild` it is refused until `build.sh` has run again; the message now says
  "no finished build of this recipe". Linux and Windows builds now produce byte-identical libraries
  from different build directories with the same toolchain.

## 0.3.0

- `build.sh --stamp` answers for every target on every computer, so `nim apidoc` also works on
  an Arm computer.
- Breaking: `refuseOutsideArea = true` now also refuses points flagged by `outsideCrs` (below).
  The point API names the CRS in `ProjTransformError`. The array API counts the point in both
  `failed` and `outsideCrs`.
- Breaking: a CRS with a negative scale factor is refused (`ProjAxisError`). ESRI:102470 to
  ESRI:102489 state east, north, but x runs west and y south; before, both signs came out turned
  without a word. `allowOtherAxes = true` takes such a CRS; the message says what to use instead.
- Breaking: `newCrs` and the text form of `newTransformer` refuse text that matches only part
  of the CRS name PROJ found (such as "Pulkovo") and has no exact match. The
  `ProjDefinitionError` lists up to five candidates with their codes.
- Breaking: a relative `-d:nimProjStaticDir` and, in a compile, a relative
  `NIMPROJSTATIC_BUILD_ROOT` are refused with a message that shows how to write an absolute path.
- Breaking: a damaged grid file (empty, not a TIFF under a `.tif` name, or a GeoTIFF cut short) is
  refused when opened. A good copy in a later grid folder is used; otherwise the grid counts as
  missing for `onlyBest` and in every report, and `GridUse` has the new field `damaged`, with
  `path`. Before, PROJ took a coarser operation (NAD27 to NAD83 at 30° N, 98° W in Texas: 2.6 m
  off) and `betterAt` named nothing better. Where a GeoTIFF cut short was the grid of the only
  operation, the point failed with `ProjTransformError`; now it goes through a ballpark, so a height can come
  out unchanged, and `isClean` is false. To get an error instead, pass `onlyBest = true` (the
  point fails) or `allowBallpark = false` (`newTransformer` raises `ProjOperationError`). The
  grid is refused also for the points that the remaining part covers, which 0.2.0 transformed with
  it. Wrong bytes in a file of the right length are not noticed (docs/limits.md).
- Breaking: `candidates`, `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere` and
  `missingGridsAnywhere` can now also raise `ProjError` itself, not only its subtypes. A
  `{.raises.}` list that names only the subtypes no longer compiles: write `ProjError`, which
  covers them. The cause: a report first asked for after `addGridDirectory` counts the grid
  folders of the moment the transformer was made, not the new ones. Before, it could say that
  nothing better exists while the transformer still worked without the grid.
- Breaking: `betterAt` for a point that is no place in the source CRS (NaN, infinity or a
  latitude beyond 90 in degrees, such as the result of the transform passed by mistake), and
  `betterIn(x, y)` when points are given and none is a place, raise `ProjTransformError`. Before,
  they gave an empty list, which reads as "nothing better".
- Breaking: `betterIn(x, y)` with a geocentric source raises `ProjTransformError`: X and Y
  without Z are no place. Before, it judged them on the equator, wherever they were.
- Breaking: a program that asks `isClean` gets another answer for points far outside a CRS's own
  area: clean in 0.2.0, they are not now. `Outcome.outsideCrs` counts points outside every area
  that the source or the target CRS states. `Outcome.farOutsideCrs` counts those of them that
  are further outside than the area is wide (west, east) or high (south, north): a nonzero count
  makes `isClean` false, a point a little over the edge does not. `Outcome.furthestOutsideCrs`
  gives about how many metres outside the furthest point is.
- `betterForLast`: the operations a missing grid keeps out that would have been more accurate
  for the points of the last call. It needs no point, so it can be asked after arrays were
  transformed in place and after `inverse`.
- A `Crs` tells what it is: `kind`, `area`, `areaName`, `unitName`, `deprecated`, `ellipsoid`,
  and its text as `toProjString` and `toProjJson`.
- `scaleFactors`: the scale (along the meridian, along the parallel, of areas) and the meridian
  convergence of a projected CRS at a place. Where it cannot measure them, as at a pole or a
  cut in the map, it raises `ProjTransformError`.
- `geodesic` and `geodesicPoint`: the distance and azimuths between two points, and the point at
  a distance and azimuth from another, on the ellipsoid of a geographic CRS.
- `findCrs`: the CRS whose name holds the given words, whose area of use holds a place, or both.
- `getEpsgMatches`: suggests EPSG codes for a CRS that carries none, with PROJ's confidence. It
  chooses nothing.
- A grid folder named with a separator at its end (`grids/`, `./`, `/`, `C:\`) is searched like
  the same folder without it. Before, none of its grids was found, and the reports called them
  missing.
- A damaged grid named in a PROJ string or WKT by its full path or with a leading `@` is
  reported as damaged; a good one with `@` is reported with its path. The check follows SubIFDs,
  and the error of a transformer that cannot be made names every damaged copy.
- An error shows its own reason only; before, one that was caught could lend its reason to the
  next.
- Two compiles that build PROJ into one output folder (`-d:nimProjStaticDir`) at the same time
  wait for each other also when their build roots differ, and an output folder that cannot be
  written stops the build at once.
- A transformer that cannot be made for want of grids names them in its error: at most five
  missing files, every damaged one. The error of a failed point names the grid files it found.
- Nothing is printed to stderr for a damaged GeoTIFF grid: importing `nimProjStatic` switches
  off libtiff's process-wide error and warning handlers.
- With `NIMPROJSTATIC_BUILD_ROOT` set, the command that "no native PROJ build" tells you to run
  sets it too, so it builds where the compile looks.
- A compile with another memory manager than arc, atomicArc or orc (such as `--mm:refc`) stops
  with a message that says so, not with a `=destroy` signature error, and before the native
  PROJ build is looked for (a first compile no longer builds PROJ before it stops).

## 0.2.0

- The first compile prints the native build log's path in the build root, including with `-d:nimProjStaticDir`.
- New documentation: guides for grid files and for finding a CRS, a page of limits, errors
  and common mistakes, and one on the architecture. Start at `docs/index.md`.
- `nim apidoc` writes `docs/api.md`. A wrapped signature keeps its comment; a public entry with none is an error.
- An installed package has `LICENSE` and `THIRD-PARTY.md` in its `nimProjStatic/` folder.
- Compiles with `-d:nimProjStaticDir` check the entire native build stamp for the target.
  A build for another target or with other pinned sources, accepted before, is now rebuilt,
  or refused with `-d:nimProjStaticNoAutoBuild`.
- `nim check` and nimsuggest (editors) work on a module that imports the package, with or
  without the native build: they run no build script, so the library takes the conventional
  `build/<target>` folder and checks nothing there. Compiling is unchanged.
- `crsCatalog`: the CRS in the embedded database (by kind and authority, on one celestial body, Earth by default; deprecated ones
  optional) as plain `CrsInfo` values with name, area of use and projection method, for a
  name search.
- Fixed: a point that failed hid the operation PROJ moved to, so the next point on that
  operation was reported with the previous one (a 24 m operation as NADCON's 0.15 m).
- `allowBallpark = false` refuses only where PROJ took its last resort; a sole operation is
  no longer refused outside its stated area (`outsideArea` still counts it).
  `refuseOutsideArea = true` refuses every point outside the stated area. The world is
  unbounded, as in PROJ. A geocentric CRS no longer counts as an untransformed height.
  `used`/`Outcome.operation` -2 is documented.
- Every call checks the thread (the accessors and `isNil` too). A default or moved-from
  `ProjContext`, `Crs` or `Transformer` raises `AssertionDefect`, also with `-d:danger`;
  `isNil` for `ProjContext` and `Transformer`. An empty (default or moved-from) `Crs` has
  exceptions: `newTransformer` raises `ValueError` for it, as source or target; `$` gives
  "(empty Crs)"; `==` and `isEquivalentTo` accept it.
- A link in a grid directory is followed only to a place below a grid directory.
- PROJ's user directory is set (no `$HOME` probe); the bundled SQLite is built with
  `SQLITE_TEMP_STORE=3` and `SQLITE_OMIT_RANDOMNESS` (no `/var/tmp`, no `/dev/urandom`).
- `build.sh` (recipe 3): curl or wget, stalled downloads abandoned, retries on every error
  with curl 7.71+, SQLite's mirrors, `NIMPROJSTATIC_MIRROR`, `--download`, `--stamp`; a
  complete build in a read-only package folder is used; a lock with the owner's pid and
  start time, removed when stale by one waiter only. With `-d:nimProjStaticDir` and a
  finished build there no shell is run. `nim docs` documents the public modules only.
  THIRD-PARTY.md: the run-time libraries zig links into Windows programs.
- `newTransformer` no longer runs the full operation search (every grid PROJ knows of
  counted as present); the first report that needs it does (`candidates`, `betterAt`,
  `betterIn`, `betterAnywhere`, `isBestAnywhere`, `missingGridsAnywhere`), or creation with
  `onlyBest`. EPSG:4979 to EPSG:9518 (WGS 84, 3D, to WGS 84 + EGM2008 height): 0.12 s
  to make instead of 3.8 s; the first report 3.6 s. `candidates` now lists first the
  operations PROJ transforms with, then the full search's others: indices are stable
  across the search, but differ from 0.1.0's (which listed the full search's ranking
  first). A failed deferred search raises `ProjOperationError` at the call that needed
  it; the next call tries again.
- The native libraries build themselves: compiling a program that imports the library runs
  `native/build.sh` for the target when they are missing (into `build/<target>/`, or a
  per-user cache when the package folder is read-only), under a lock, with a stamp written
  last. `-d:nimProjStaticNoAutoBuild` restores the stop-with-a-message behaviour.
- `-d:nimProjStaticExternalSqlite` leaves SQLite out of the link line, for a program that
  supplies its own; `newProjContext` then raises `ProjError` when that SQLite does not suit
  PROJ (not thread-safe, older than 3.11), before PROJ opens its database.
- `build.sh`: paths with spaces, archive checks before reusing unpacked sources, no build
  paths in the libraries. THIRD-PARTY.md lists the licences found inside PROJ (Apache-2.0
  with its text, BSD-3-Clause, MIT/X11) and the EPSG Terms of Use.

## 0.1.0

- First release. PROJ 9.9.0 (with the EPSG dataset v13.102), SQLite 3.54.1, libtiff 4.7.1
  and zlib 1.3.1, built statically from pinned, checksummed sources by
  `src/nimProjStatic/native/build.sh` for Linux (x86-64, aarch64) and Windows x86-64 (zig).
  The database is embedded; no `proj.db`, `proj.ini`, `PROJ_DATA` or `PROJ_AUX_DB` is read.
- `ProjContext`: one per thread (checked: `ProjThreadError`), not copyable; grid directories
  (`newProjContext`, `addGridDirectory`, `gridDirectories`), the only place grid files are
  opened from (not the working directory, nor a path a PROJ string names elsewhere);
  `projVersion`, `databaseMetadata`. Network access is not compiled in.
- `Crs` from an authority code, WKT, PROJ JSON or a PROJ string with `+type=crs`: `name`,
  `id`, `axes`, `toWkt` (WKT2:2019, WKT2:2015, WKT1 GDAL, WKT1 ESRI), `==` (strict),
  `isEquivalentTo` (with `ignoreAxisOrder`), `$`.
- `Transformer`: x east, y north (and z up) in degrees or the CRS's linear unit, after PROJ's
  normalization; a CRS for which that is false is refused (`ProjAxisError`) unless
  `allowOtherAxes`, and `sourceAxes`, `targetAxes` tell the axes. `transform` and `inverse`
  of a `Coord` (with an epoch `t`), and in place over arrays of x, y (and z), with one epoch
  or one per point, and optionally the operation used for each point (`used`); `area` of
  interest, `allowBallpark` (which also refuses PROJ's last resort outside every area of
  use), `onlyBest`.
- Never silent about accuracy: each transform gives an `Outcome` (`lastOutcome` for a point):
  points failed, through a ballpark operation, outside the area of use of the operation PROJ
  chose, through a time-dependent operation without an epoch, with an untransformed height
  (`heightUntransformed`), or of unknown accuracy, the worst stated accuracy, the operation
  used (`isClean`). `lastUsedOperation`. `candidates` (`Operation`: name, pipeline, stated
  accuracy, ballpark, time dependence, grids with their availability and download URL, area
  of use); the operations a missing grid keeps out that would be strictly more accurate at a
  place: `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`, `missingGrids`,
  `missingGridsAnywhere`.
- `ProjError` (PROJ's message and error number), `ProjDefinitionError`,
  `ProjOperationError`, `ProjTransformError`, `ProjAxisError`, `ProjThreadError`.
