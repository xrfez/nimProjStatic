# Changelog

## Unreleased

- The native libraries build themselves: compiling a program that imports the library runs
  `native/build.sh` for the target when they are missing (into `build/<target>/`, or a
  per-user cache when the package folder is read-only), under a lock, with a stamp written
  last. `-d:nimProjStaticNoAutoBuild` restores the stop-with-a-message behaviour.
- `-d:nimProjStaticExternalSqlite` leaves SQLite out of the link line, for a program that
  supplies its own; `private/sqlitecheck.nim` tells whether it suits PROJ.
- `build.sh`: paths with spaces, archive checks before reusing unpacked sources, no build
  paths in the libraries. THIRD-PARTY.md lists the licences found inside PROJ (Apache-2.0
  with its text, BSD-3-Clause, MIT/X11) and the EPSG Terms of Use.

## 0.1.0

- First release. PROJ 9.9.0 (with the EPSG dataset v13.102), SQLite 3.54.1, libtiff 4.7.1
  and zlib 1.3.1, built statically from pinned, checksummed sources by
  `src/nimProjStatic/native/build.sh` for Linux (x86-64, aarch64) and Windows x86-64 (zig).
  The database is embedded; no `proj.db`, `proj.ini` or `PROJ_DATA` is read.
- `ProjContext`: one per thread, not copyable; grid directories (`newProjContext`,
  `addGridDirectory`, `gridDirectories`); `projVersion`, `databaseMetadata`. Network access
  is not compiled in.
- `Crs` from an authority code, WKT, PROJ JSON or a PROJ string with `+type=crs`: `name`,
  `id`, `toWkt` (WKT2:2019, WKT2:2015, WKT1 GDAL, WKT1 ESRI), `==` (strict),
  `isEquivalentTo` (with `ignoreAxisOrder`), `$`.
- `Transformer`: longitude/easting, latitude/northing order always; `transform` and
  `inverse` of a `Coord`, and in place over arrays of x, y (and z) with the count of points
  that failed (set to +Inf); `area` of interest, `allowBallpark`, `onlyBest`.
- The accuracy report: `candidates`, `skippedBetter`, `missingGrids`, `isBestAvailable`,
  `lastUsedOperation` (`Operation`: name, pipeline, stated accuracy, ballpark, grids with
  their availability and download URL, area of use).
- `ProjError` (PROJ's message and error number), `ProjDefinitionError`,
  `ProjOperationError`, `ProjTransformError`.
