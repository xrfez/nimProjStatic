# Getting started

Add the package as the [README](../../README.md#install) says, then import `nimProjStatic`.

## The first compile

PROJ is C++. It is built once, from pinned source releases, into static libraries that your
program links. You do not run anything: the first compile of a program that imports
`nimProjStatic` builds them, at compile time, for the target you compile for, and prints
where. That takes some minutes. Later compiles find the finished build and only read a stamp
file. On Linux and macOS the first compile needs:

- `sh`, `curl` (or `wget`), `sha256sum` (or `shasum`)
- CMake 3.22.1 or newer
- a C compiler and a C++17 compiler (`cc` and `c++`, or `$CC` and `$CXX`)
- to build a Windows program from there: [zig](windows.md#cross-build-from-linux) and LLVM's
  `llvm-objcopy` and `llvm-nm`
- a network connection, for about 15 MB of source archives, each checked against its SHA-256

On Windows itself nothing is built. You need 64-bit Nim with MinGW GCC, Windows 10 version
1803 or newer, and a finished library, which the compile downloads. None is published for the
current version yet: [on Windows](windows.md#on-windows) says how to bring one.

The libraries go into `build/<target>/` beside `nimProjStatic.nimble`. When that folder cannot
be written and holds no finished build, they go into a cache. A build that fails stops the compile with the end of its log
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

Make a transformer once and use it for every point: making one costs many thousand times what
moving a point does. From WGS 84 to UTM 14N it took 47 ms to make one and move a point, and
0.3 µs for each further point (CPU time, release build, Linux x86-64 desktop computer, the
smallest of 3 runs); other pairs of systems take longer to make.

## One point

`transform(t, point)` returns the point and raises `ProjTransformError` when it cannot be
transformed. `t.lastOutcome` then tells how it went. `inverse` is the same backwards.

## Arrays in place

`transform(t, xs, ys)` and `(xs, ys, zs)` return an `Outcome` and work in place with no
allocation per point. The first point judged allocates the transformer's area caches.
They also take `epoch = ...` for all points, and `used: var openArray[int16]`,
which receives the operation of each point. `epochs`, one per point, goes with `zs`. A point
that fails comes out as +Inf (NaN stays NaN).

## Map rectangles

Use `transformBounds` for a rectangle in the source CRS and `inverseBounds` for a
rectangle in the target CRS. In this example the tile is in UTM zone 14N.

```nim
import nimProjStatic

let ctx = newProjContext()
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
let tile = Bounds(minX: 400_000, minY: 3_200_000, maxX: 600_000, maxY: 3_600_000)

let extent = t.inverseBounds(tile)
doAssert t.lastOutcome.isClean

let southwest = t.inverse(Coord(x: tile.minX, y: tile.minY))
let northeast = t.inverse(Coord(x: tile.maxX, y: tile.maxY))
doAssert abs((southwest.x - extent.minX) - 0.038964) < 0.000001
doAssert abs((extent.maxY - northeast.y) - 0.004509) < 0.000001
```

The sampled extent is about 100.064880° W to 97.935120° W and 28.924013° N to
32.537355° N. The two corners miss about 0.038964° of longitude on the west and
0.004509° of latitude on the north. Increase `densify` to sample more densely.

For a world map in Web Mercator (`EPSG:3857`), clip the input latitude to ±85.06°,
the CRS's stated limits. At ±90°, PROJ returns northings of about ±242,528,681 m.

For a geographic rectangle from 170° E to 170° W, pass `minX: 170, maxX: -170`.
A projected extent has one continuous x interval. In `EPSG:3857` the crossing
rectangle spans the full world width of about 40,075 km. To keep the two pieces,
split the input into `[170, 180]` and `[-180, -170]` and transform each with the same
latitude limits. For a crossing geographic result, split it into `[minX, 180]` and
`[-180, maxX]`.

The default `densify = 21` can miss an extremum. With longitudes −180° to 180°
and latitudes 60° N to 90° N, the extent in `EPSG:3413` falls short by about 8.5 km.
This polar CRS requires `allowOtherAxes = true`. For mainland France, a box from
5° W to 9.9° E and 42° N to 51° N falls about 8.5 m short to the south in `EPSG:2154`.
Increase `densify` for denser sampling and add a margin when the extent needs to
cover the whole window.

## Reading the Outcome

`failed` counts the points that were not transformed. `isClean` is true when no point
failed, went through a ballpark operation or one outside its area of use, lies far outside the
area of either CRS, and so on. A point a little outside the area of a CRS is clean:
`outsideCrs` counts it, and `furthestOutsideCrs` tells how far out the furthest one is.
`worstAccuracy` is the worst stated accuracy, in metres, of the operations used.
[The accuracy report](../accuracy.md) explains every field, what the report costs, and how to
ask whether a better operation exists.

## Next

- [A more accurate result with a grid file](grids.md)
- [Find a CRS and read what it says](find-a-crs.md), with axis order and units
- [Limits, errors and common mistakes](../limits.md), with threads and what a program gets
