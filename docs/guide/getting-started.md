# Getting started

Add the package as the [README](../../README.md#install) says, then import `nimProjStatic`.

## The first compile

PROJ is C++. It is built once, from pinned source releases, into static libraries that your
program links. You do not run anything: the first compile of a program that imports
`nimProjStatic` builds them, at compile time, for the target you compile for, and prints
where. That takes some minutes. Later compiles find the finished build and only read a stamp
file. The first compile needs:

- `sh`, `curl` (or `wget`), `sha256sum` (or `shasum`)
- CMake 3.16 or newer
- a C compiler and a C++17 compiler (`cc` and `c++`, or `$CC` and `$CXX`)
- for Windows: [zig](windows.md)
- a network connection, for about 15 MB of source archives, each checked against its SHA-256

The libraries go into `build/<target>/` beside `nimProjStatic.nimble`, or into a cache when
that folder cannot be written. A build that fails stops the compile with the end of its log
and the tool that is missing. To have a compile stop with a message instead of building,
compile with `-d:nimProjStaticNoAutoBuild`. More in
[the native build](../native-build.md).

## A whole program

```nim
import std/options
import nimProjStatic

let ctx = newProjContext() # one per thread
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM zone 14N

# One point: longitude, latitude in; easting, northing (metres) out.
let p = t.transform(Coord(x: -99.5, y: 30.5))
echo p.x, " ", p.y
doAssert abs(p.x - 452_019.44) < 0.01

# Arrays, in place.
var xs = @[-99.5, -99.0]
var ys = @[30.5, 31.0]
let o = t.transform(xs, ys)
echo xs, " ", ys
doAssert o.failed == 0 and o.isClean

# NAD27 -> NAD83, Texas Central, with no grid file: which operation, how accurate,
# and what the missing grids keep out at this point.
let nad = ctx.newTransformer("EPSG:32039", "EPSG:2277")
let point = Coord(x: 2_100_000.0, y: 500_000.0) # US survey feet
discard nad.transform(point)
echo nad.lastUsedOperation.get.name
echo nad.lastOutcome.worstAccuracy
for g in nad.betterAt(point).missingGrids:
  echo "missing grid: ", g.name, " ", g.url
doAssert nad.lastOutcome.worstAccuracy == some(11.0)
```

It prints:

```text
452019.4386299148 3374297.773488278
@[452019.4386299148, 500000.0] @[3374297.773488278, 3429601.93377706]
Inverse of Texas CS27 Central zone + NAD27 to WGS 84 (6) + Inverse of NAD83 to WGS 84 (1) + SPCS83 Texas Central zone (US survey foot)
some(11.0)
missing grid: us_noaa_nadcon5_nad27_nad83_1986_conus.tif https://cdn.proj.org/us_noaa_nadcon5_nad27_nad83_1986_conus.tif
missing grid: us_noaa_conus.tif https://cdn.proj.org/us_noaa_conus.tif
```

## One point

`transform(t, point)` returns the point and raises `ProjTransformError` when it cannot be
transformed. `t.lastOutcome` then tells how it went. `inverse` is the same backwards.

## Arrays in place

`transform(t, xs, ys)` and `(xs, ys, zs)` work in place with no allocation and return an
`Outcome`. They also take `epoch = ...` for all points or `epochs` per point, and
`used: var openArray[int16]`, which receives the operation of each point. A point that fails
comes out as +Inf (NaN stays NaN).

## Reading the Outcome

`failed` counts the points that were not transformed. `isClean` is true when there is nothing
to tell: no failure, no ballpark operation, no point outside the area of use, and so on.
`worstAccuracy` is the worst stated accuracy, in metres, of the operations used.
[The accuracy report](../accuracy.md) explains every field, what the report costs, and how to
ask whether a better operation exists.

## Grids

Grid files are read only from directories you name, at run time. A missing grid is reported,
never fetched: download it from the reported address into a directory of yours. A directory
that does not exist raises `ValueError`.

```nim fragment
let ctx = newProjContext(["/path/to/grids"])
```

## Axes

x is east and y north (z up) in degrees or the CRS's linear unit, after PROJ normalizes the
CRS (EPSG:4326, EPSG:2180, EPSG:3035 are northing first in their own definition). A CRS for
which that is false, such as EPSG:2065 (south, west) or EPSG:4807 (grads), is refused with
`ProjAxisError`; with `allowOtherAxes = true` the coordinates are in the axes `sourceAxes`
and `targetAxes` give. Geocentric CRS are X, Y, Z in metres.

## Threads

A `ProjContext` and everything made with it belong to the thread that made the context
(PROJ's objects belong to their context, which is not thread-safe, and the references between
them are not atomic): every call checks it, the cheap accessors and `isNil` too, and raises
`ProjThreadError` on another thread (the test suite calls each one from another thread). Make
a context per thread, and do not send a `Crs` or `Transformer` to another thread at all:
destroying it there is not checked. A `ProjContext` and a `Transformer` cannot be copied
(move them); a `Crs` can, and copies share one immutable object. CRS and transformers keep
their context's PROJ state alive, so they stay valid after the `ProjContext` is gone.

## Errors

Everything PROJ reports raises a `ProjError` subtype carrying PROJ's message and error number.
An unreadable CRS raises `ProjDefinitionError`. Arguments this package refuses itself (arrays
of different lengths, CRS from two contexts, a grid directory that does not exist) raise
`ValueError`. Using a default or moved-from `ProjContext`, `Crs` or `Transformer` is a
programming error: it raises `AssertionDefect`, with `-d:danger` too (`isNil` tells such an
object).

## What a program gets

- About 17 MB added to the executable (16.8 MB stripped on Linux, 16.9 MB on Windows),
  mostly the embedded database.
- Run-time dependencies on Linux: libstdc++, libm, libgcc_s and libc only.
- PROJ opens no file but the grid files below the directories you give (a link there only to
  a place that is below one of them too) and its own small files compiled into the library
  (`proj.ini`, init files such as `nad27`): not the working directory, `PROJ_DATA`,
  `PROJ_LIB`, `PROJ_AUX_DB`, PROJ's user directory, a PROJ installation, a path a PROJ string
  names elsewhere, or a `proj.db` or `proj.ini` anywhere. The test suite runs with all of
  these set to decoys, a link out of a grid directory among them, and checks it.
- Not checked by the test suite, but by tracing the program's file calls on Linux: the SQLite
  inside is built to keep its temporary data in memory and to read no `/dev/urandom`, and
  PROJ is given its user directory, so nothing looks at `/var/tmp` or `$HOME` either.
- PROJ's messages are not printed to stderr: they are in the exceptions.
