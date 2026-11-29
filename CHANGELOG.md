# Changelog

## Unreleased

- `newTransformer` no longer runs the full operation search (every grid PROJ knows of
  counted as present); the first report that needs it does (`candidates`, `betterAt`,
  `betterIn`, `betterAnywhere`, `isBestAnywhere`, `missingGridsAnywhere`), or creation with
  `onlyBest`. WGS 84 to WGS 84 + EGM2008 height: 0.12 s to make instead of 3.8 s; the first
  report 3.6 s. `candidates` now lists first the operations PROJ transforms with, then the
  full search's others: indices are stable across the search, but differ from 0.1.0's
  (which listed the full search's ranking first). A failed deferred search raises
  `ProjOperationError` at the call that needed it; the next call tries again.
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
