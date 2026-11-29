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
  per point, which operation it used, its stated accuracy, and whether a point went through a
  ballpark, an operation outside its area, a time-dependent one without an epoch, or kept its
  height untransformed; and which better operations a missing grid keeps out, where.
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
code links. The build needs:

- `sh`, `curl` (or `wget`), `sha256sum` (or `shasum`)
- CMake 3.16 or newer (Ninja is used when present)
- a C compiler and a C++17 compiler (`cc` and `c++`, or `$CC` and `$CXX`)
- for Windows: [zig](https://ziglang.org) (the build cross-compiles from Linux)

It downloads PROJ 9.9.0, SQLite 3.54.1, libtiff 4.7.1 and zlib 1.3.1, checks each against
its SHA-256, and builds them into `build/<target>/` (`lib/`, `include/`) beside
`nimProjStatic.nimble`. On a 32-core machine: about 1.5 min for Linux, 2 min for Windows;
about 0.5 GB of disk while building (`KEEP_WORK=1` keeps the build trees), 25 MB (Linux) or
75 MB (Windows) of libraries after.

In this repository:

```sh
nim buildNative          # this machine: build/linux-x86_64
nim buildNativeWindows   # build/windows-x86_64, with zig
```

In a project that uses this package, run the same script once in the package's directory:

```sh
# Nimble (installed packages keep only src/, so the script is under nimProjStatic/):
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh"
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh" windows-x86_64
# Atlas or a checkout in deps/:
sh deps/nimProjStatic/src/nimProjStatic/native/build.sh
```

Until that is done, compiling stops with an error naming the command. Nothing is built
behind your back by `nimble install`: the build takes minutes and needs CMake and a C++
compiler, and failing halfway inside an install would be worse than one explicit step.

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
- No file is read but the grid files below the directories you give: not the working
  directory, `PROJ_DATA`, `PROJ_LIB`, `PROJ_AUX_DB`, PROJ's user directory, a PROJ
  installation, a path a PROJ string names elsewhere, or a `proj.db` or `proj.ini` anywhere
  (the test suite runs with all of these set to decoys). PROJ's own small files (`proj.ini`,
  init files such as `nad27`) come from the library.
- PROJ's messages are not printed to stderr: they are in the exceptions.

## API

| Module | |
|---|---|
| `context` | `ProjContext` (`newProjContext(gridDirs)`, `addGridDirectory`, `gridDirectories`), `projVersion`, `databaseMetadata` |
| `crs` | `Crs` (`newCrs`, `name`, `id`, `axes`, `toWkt`, `==`, `isEquivalentTo`, `$`, `isNil`), `Axis`, `WktVersion` |
| `transform` | `Transformer` (`newTransformer(source, target, area, allowBallpark, onlyBest, allowOtherAxes)`, `transform`, `inverse`, `lastOutcome`, `lastUsedOperation`, `candidates`, `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`, `missingGridsAnywhere`, `source`, `target`, `sourceAxes`, `targetAxes`, `area`, `heightUntransformed`), `Outcome` (`isClean`), `Coord` (with an epoch `t`), `NoEpoch`, `Operation`, `GridUse`, `LonLatBox`, `missingGrids` |
| `errors` | `ProjError` (with PROJ's `code`), `ProjDefinitionError`, `ProjOperationError`, `ProjTransformError`, `ProjAxisError`, `ProjThreadError` |

`nim docs` builds the API reference. [docs/accuracy.md](docs/accuracy.md) explains the
accuracy report, [docs/native-build.md](docs/native-build.md) the native build.

**Transforming.** `transform(t, point)` returns the point and raises `ProjTransformError`
when it cannot be transformed; `t.lastOutcome` then tells how it went. The array forms
`transform(t, xs, ys)`, `(xs, ys, zs)`, with `epoch = ...` or per-point `epochs`, and with a
`used: var openArray[int16]` receiving the operation of each point, work in place and return
the `Outcome`; a point that fails comes out as +Inf (NaN stays NaN). `inverse` is the same
backwards.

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
between them are not atomic): every call checks it and raises `ProjThreadError` on another
thread. Make a context per thread, and do not send a `Crs` or `Transformer` to another thread
at all: destroying it there is not checked. A `ProjContext` and a `Transformer` cannot be
copied (move them); a `Crs` can, and copies share one immutable object. CRS and transformers
keep their context's PROJ state alive, so they stay valid after the `ProjContext` is gone.

**Errors.** Everything PROJ reports raises a `ProjError` subtype carrying PROJ's message
and error number. Arguments this package refuses itself (arrays of different lengths, CRS
from two contexts, a grid directory that does not exist) raise `ValueError`.

## Tests

```sh
nim buildNative
nim test            # or: nim testRelease
nim windowsTests    # cross-builds the test programs for Windows (tests/bin/windows)
```

## Licence

MIT (see [LICENSE](LICENSE)). The programs built with this package contain PROJ (MIT),
SQLite (public domain), libtiff and zlib (permissive licences) and the EPSG dataset: see
[THIRD-PARTY.md](THIRD-PARTY.md).
