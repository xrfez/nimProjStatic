# nimProjStatic

Coordinate transformations in Nim with [PROJ](https://proj.org) compiled in: PROJ, SQLite
and PROJ's EPSG database are linked statically into your program, so it needs no PROJ
installation and never reads a `proj.db` from the disk. Linux and Windows (cross-built with
zig).

- **CRS** from `"EPSG:nnnn"`, WKT or a PROJ string; name, identifier, axes, WKT out, equality.
- **Transformers** between two CRS: one point, or arrays of x, y (and z, and epochs) in place
  with no allocation; forward and inverse. x is **east and y north** (longitude or easting
  first), whatever axis order the CRS itself defines, in degrees or the CRS's linear unit; a
  CRS for which that would be false (south-oriented Krovak, grads) is refused unless asked for.
- **Never silent about accuracy.** PROJ quietly uses a coarser operation when the best one
  needs a grid file that is not there (NAD27 to NAD83 in Texas without `us_noaa_conus.tif`:
  2.18 m off), a ballpark or any grid-free operation for a point outside every area of use,
  and an operation's reference epoch when none is given. Every transform says, per call or
  per point, which operation it used (the test suite compares that, point by point, with
  PROJ's own record, over 20 000 random points with failures among them), its stated
  accuracy, and whether a point went through a ballpark, an operation outside its stated
  area, a time-dependent one without an epoch, or kept its height untransformed; and which
  better operations a missing grid keeps out, where.
- **Grids** are read only from directories you name, at run time. Network access is not
  compiled in: a missing grid is reported, never fetched.

Status: 0.1.0, the first stage. PROJ 9.9.0, EPSG dataset v13.102.

## Quick start

```nim
import std/options
import nimProjStatic

let ctx = newProjContext()                            # one per thread
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM zone 14N
let p = t.transform(Coord(x: -99.5, y: 30.5))         # longitude, latitude
echo p.x, " ", p.y                                    # easting, northing (m)

# Arrays, in place: the Outcome counts the points that failed (set to Inf), went
# through a ballpark, ...
var xs = @[-99.5, -99.0]
var ys = @[30.5, 31.0]
let o = t.transform(xs, ys)
doAssert o.failed == 0 and o.isClean

# Which operation, how accurate, and what a missing grid keeps out where you work.
let nad = ctx.newTransformer("EPSG:32039", "EPSG:2277") # NAD27 -> NAD83, Texas Central
discard nad.transform(Coord(x: 2_100_000.0, y: 500_000.0))
echo nad.lastUsedOperation.get.name, " ", nad.lastOutcome.worstAccuracy
for g in nad.betterAt(Coord(x: 2_100_000.0, y: 500_000.0)).missingGrids:
  echo "missing grid: ", g.name, " ", g.url   # e.g. us_noaa_conus.tif

# With the grid in a directory of yours (raises ValueError if it does not exist):
#   let ctx = newProjContext(["/path/to/grids"])
```

## Building the native part

PROJ is C++ and is built once, from pinned source releases, into static libraries the Nim
code links. **You do not run anything**: the first compile of a program that imports
`nimProjStatic` builds them by itself, at compile time, for the target you compile for
(Linux x86-64 or aarch64, or Windows x86-64 with zig: see below), and prints where. Later
compiles find the finished build and only read a stamp file. What that first compile needs
on the machine:

- `sh`, `curl` (or `wget`), `sha256sum` (or `shasum`)
- CMake 3.16 or newer (Ninja is used when present)
- a C compiler and a C++17 compiler (`cc` and `c++`, or `$CC` and `$CXX`)
- for Windows: [zig](https://ziglang.org) (the build cross-compiles from Linux)

A build that fails stops the compile with the end of its log and the tool that is missing.

It downloads about 15 MB of pinned source archives, PROJ 9.9.0 (`github.com`), SQLite 3.54.1
(`www.sqlite.org`), zlib 1.3.1 (`github.com`) and libtiff 4.7.1 (`download.osgeo.org`), checks
each against its SHA-256, and builds them into `build/<target>/` (`lib/`, `include/`) beside
`nimProjStatic.nimble`; if that folder cannot be written (a read-only package folder), into
`$XDG_CACHE_HOME/nimProjStatic/` (default `~/.cache/nimProjStatic/`). On a 32-core machine
this takes about 1.5 min for Linux and 1 to 1.5 min for Windows (7 CPU-minutes: about 8
minutes on 4 cores), and about 0.5 GB of disk while building, 25 MB (Linux) or 75 MB
(Windows) of libraries after. Two compiles started at once share one build: the second
waits. The details, the stamp and the checksums' origin are in
[docs/native-build.md](docs/native-build.md).

To stop a compile from building (and have it stop with a message instead), compile with
`-d:nimProjStaticNoAutoBuild`. To build explicitly, in this repository:

```sh
nim buildNative          # this machine: build/linux-x86_64
nim buildNativeWindows   # build/windows-x86_64, with zig
```

or, in a project that uses this package, run the script yourself:

```sh
# Nimble (installed packages keep only src/, so the script is under nimProjStatic/):
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh"
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh" windows-x86_64
# Atlas or a checkout in deps/:
sh deps/nimProjStatic/src/nimProjStatic/native/build.sh
```

Nothing is built by `nimble install` itself, only by the first compile that needs it.

**Your own SQLite.** A program that compiles SQLite itself (the amalgamation) would
otherwise silently run PROJ on it. Compile with `-d:nimProjStaticExternalSqlite` to say so
on purpose: the SQLite from the native build is then not linked, and yours must be
thread-safe and 3.11 or newer: `newProjContext` raises `ProjError` with the reason when it
is not. It cannot tell a SQLite switched to single-thread mode at run time, and yours may use
its temporary directory (see docs/native-build.md).

To keep one build for several projects, give the script an output directory and compile
with `-d:nimProjStaticDir=<that directory>`:

```sh
sh .../native/build.sh linux-x86_64 ~/opt/nimProjStatic/linux-x86_64
nim c -d:nimProjStaticDir=$HOME/opt/nimProjStatic/linux-x86_64 app.nim
```

### Windows

The Windows libraries are compiled by zig, so the Nim program must be compiled with zig as
its C compiler and linker too (zig's C++ runtime is libc++):

```sh
nim c --os:windows --cpu:amd64 --cc:clang --clang.exe:zigcc --clang.linkerexe:zigcc \
  --passC:"-target x86_64-windows-gnu" --passL:"-target x86_64-windows-gnu" app.nim
```

where `zigcc` is a script running `zig cc "$@"` (`tools/zigcc` here). The executable
imports only KERNEL32, SHELL32, WS2_32 and the universal C runtime.

## What a program gets

- About 17 MB added to the executable (16.8 MB stripped on Linux, 16.9 MB on Windows),
  mostly the embedded database.
- Run-time dependencies on Linux: libstdc++, libm, libgcc_s and libc only.
- PROJ opens no file but the grid files below the directories you give (a link there only
  to a place that is below one of them too) and its own small files compiled into the
  library (`proj.ini`, init files such as `nad27`): not the working directory, `PROJ_DATA`,
  `PROJ_LIB`, `PROJ_AUX_DB`, PROJ's user directory, a PROJ installation, a path a PROJ string
  names elsewhere, or a `proj.db` or `proj.ini` anywhere. The test suite runs with all of
  these set to decoys, a link out of a grid directory among them, and checks it.
- Not checked by the test suite, but by tracing the program's file calls on Linux: the SQLite
  inside is built to keep its temporary data in memory and to read no `/dev/urandom`, and PROJ
  is given its user directory, so nothing looks at `/var/tmp` or `$HOME` either.
- PROJ's messages are not printed to stderr: they are in the exceptions.

## API

| Module | |
|---|---|
| `context` | `ProjContext` (`newProjContext(gridDirs)`, `addGridDirectory`, `gridDirectories`, `isNil`), `projVersion`, `databaseMetadata` |
| `crs` | `Crs` (`newCrs`, `name`, `id`, `axes`, `toWkt`, `==`, `isEquivalentTo`, `$`, `isNil`), `Axis`, `WktVersion` |
| `catalog` | `crsCatalog(kinds, authority, deprecated, body)` listing the database's CRS as `CrsInfo` (`id`, `authority`, `code`, `name`, `kind`, `deprecated`, `areaName`, `area`, `projectionMethod`), `CrsKind` |
| `transform` | `Transformer` (`newTransformer(source, target, area, allowBallpark, onlyBest, allowOtherAxes, refuseOutsideArea)`, `transform`, `inverse`, `lastOutcome`, `lastUsedOperation`, `candidates`, `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`, `missingGridsAnywhere`, `source`, `target`, `sourceAxes`, `targetAxes`, `area`, `heightUntransformed`, `isNil`), `Outcome` (`isClean`), `Coord` (with an epoch `t`), `NoEpoch`, `Operation`, `GridUse`, `LonLatBox`, `missingGrids` |
| `errors` | `ProjError` (with PROJ's `code`), `ProjDefinitionError`, `ProjOperationError`, `ProjTransformError`, `ProjAxisError`, `ProjThreadError` |

`nim docs` builds the API reference. [docs/accuracy.md](docs/accuracy.md) explains the
accuracy report, [docs/native-build.md](docs/native-build.md) the native build.

**Transforming.** `transform(t, point)` returns the point and raises `ProjTransformError`
when it cannot be transformed; `t.lastOutcome` then tells how it went. The array forms
`transform(t, xs, ys)`, `(xs, ys, zs)`, with `epoch = ...` or per-point `epochs`, and with a
`used: var openArray[int16]` receiving the operation of each point, work in place and return
the `Outcome`; a point that fails comes out as +Inf (NaN stays NaN). `inverse` is the same
backwards.

**When the report costs.** Making a transformer runs only PROJ's search of the operations it
can run (0.12 s for WGS 84 to WGS 84 + EGM2008 height). The full search the report needs,
counting every grid PROJ knows of as present, runs the first time a report is asked for
(`candidates`, `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`,
`missingGridsAnywhere`): 3.6 s more for that pair, 0.13 s for NAD27 to NAD83. With
`onlyBest = true` it runs when the transformer is made. Indices from transforms (`used`,
`Outcome.operation`) are the same before and after it.

**Outside the area.** `Outcome.outsideArea` counts the points outside the stated area of use
of the operation used (its box as PROJ computes it). `allowBallpark = false` refuses such a
point only where PROJ itself chose that operation as its last resort, having found no
operation for the place; a sole operation, which PROJ uses everywhere without looking at
its area, is not refused for it. `refuseOutsideArea = true` refuses every such point.

**Is it the best?** `isBestAnywhere` is true when no operation a missing grid keeps out
would be more accurate anywhere in the transformer's `area`, which is the whole world when
none was given (a missing Alaska grid then counts against work in Texas). For the place of
the work ask `betterAt(point)` or `betterIn(box)`, or give the transformer an `area`.

**Axes.** x is east and y north (z up) in degrees or the CRS's linear unit, after PROJ
normalizes the CRS (EPSG:4326, EPSG:2180, EPSG:3035 are northing first in their own
definition). A CRS for which that is false, such as EPSG:2065 (south, west) or EPSG:4807
(grads), is refused with `ProjAxisError`; with `allowOtherAxes = true` the coordinates are
in the axes `sourceAxes` and `targetAxes` give. Geocentric CRS are X, Y, Z in metres.

**Threads.** A `ProjContext` and everything made with it belong to the thread that made the
context (PROJ's objects belong to their context, which is not thread-safe, and the references
between them are not atomic): every call checks it, the cheap accessors and `isNil` too,
and raises `ProjThreadError` on another thread (the test suite calls each one from another
thread). Make a context per thread, and do not send a `Crs` or `Transformer` to another thread
at all: destroying it there is not checked. A `ProjContext` and a `Transformer` cannot be
copied (move them); a `Crs` can, and copies share one immutable object. CRS and transformers
keep their context's PROJ state alive, so they stay valid after the `ProjContext` is gone.

**Errors.** Everything PROJ reports raises a `ProjError` subtype carrying PROJ's message
and error number. Arguments this package refuses itself (arrays of different lengths, CRS
from two contexts, a grid directory that does not exist) raise `ValueError`. Using a default
or moved-from `ProjContext`, `Crs` or `Transformer` is a programming error: it raises
`AssertionDefect`, with `-d:danger` too (`isNil` tells such an object).

## Tests

```sh
nim buildNative     # optional: the first compile builds it anyway
nim test            # or: nim testRelease
nim windowsTests    # cross-builds the test programs for Windows (tests/bin/windows)
```

Run `nim fmt` from the checkout to format the Nim sources with nph 0.7.0. The Linux x86-64
test suite checks the formatting.

[contrib/devcontainer](contrib/devcontainer/README.md) is a container that builds and tests this
package without installing Nim, CMake or a compiler.

## Licence

MIT (see [LICENSE](LICENSE)). The programs built with this package contain PROJ (MIT),
SQLite (public domain), libtiff and zlib (permissive licences) and the EPSG dataset: see
[THIRD-PARTY.md](THIRD-PARTY.md), which also lists the licences of the code inside PROJ.

The EPSG Geodetic Parameter Dataset embedded in programs built with this package is owned by
IOGP (the International Association of Oil and Gas Producers) and is used under its Terms of
Use, which anyone redistributing such a program must pass on:
see [THIRD-PARTY.md](THIRD-PARTY.md#epsg-geodetic-parameter-dataset).
