# Limits, errors and common mistakes

## What it cannot do

- **Platforms.** Linux (x86-64, aarch64), macOS 11 or newer (Apple silicon, Intel), and
  Windows (x86-64, [native or cross-built](guide/windows.md)). Nim 2.2.0 or newer.
- **Threads.** A `ProjContext` and everything made with it belong to the thread that made the
  context. PROJ's objects are not thread-safe, and the references between them are not atomic.
  Make one context per thread. Do not send a `Crs` or `Transformer` to another thread:
  calls on it raise `ProjThreadError`, and destroying it there is not checked. A `ProjContext`
  and a `Transformer` cannot be copied (move them). A `Crs` can, and copies share one object.
  A CRS and a transformer stay valid after their `ProjContext` is gone.
- **Other C and C++ libraries on Windows.** With a MinGW GCC made for `msvcrt.dll`, such as Nim's
  GCC 11.1, a program that links one below `import nimProjStatic`, or with `--passL`, can hang or
  crash when it reads or writes a file.
  [Link it above the import](guide/windows.md#c-and-c-libraries-with-mingw-gcc).
- **Shared libraries (`--app:lib`).** Code at module level runs while the library is being
  loaded: an unhandled error there ends the program that loads it, and a context made there
  belongs to the thread that loaded the library.
- **No download.** Network code is not compiled in. A missing grid is
  [reported](guide/grids.md), never fetched.
- **No PROJ pipelines.** A transformer goes from one CRS to another, and PROJ chooses the
  operation. An operation given by its own string (`+proj=pipeline …`) or code is refused
  (`ProjDefinitionError`).
- **Map rectangles.** `transformBounds` and `inverseBounds` estimate the extent by sampling.
  Extrema between samples can fall outside the result, especially near a projection's seam
  or limit. Increase `densify` and add a margin when the extent needs to cover the whole window.
  The two directions each build a new bounding rectangle, so a round trip through bent edges
  can enlarge the original box. PROJ handles longitude wrapping and pole detection when the
  operation exposes its geographic degree axes. Its pole containment test requires the pole
  to be strictly inside the input rectangle. Some sets of alternate operations lack geographic
  axis information and refuse wrapped inputs with `ProjTransformError`. Split such inputs at
  180° and transform each side separately. Splitting also keeps the two parts of a crossing
  window separate when a projection such as Web Mercator puts them on opposite sides of the map.
  A mix of operations can also make PROJ return an unrolled longitude beyond ±180°.
  The rectangle call raises `ProjTransformError` in that case.
  See [map rectangles](guide/getting-started.md#map-rectangles) for measured examples.
- **Projections PROJ cannot compute.** PROJ knows some CRS but cannot compute their projection
  as they define it, such as EPSG:2985 (Polar Stereographic (variant C)) and EPSG:3752
  (Mercator (variant A), which works in EPSG:3395). `newTransformer` refuses them; `findCrs`
  finds another CRS for the same place.
- **Added shifts.** A shift added to a CRS (`+towgs84`, `+nadgrids`, TOWGS84) is ignored
  between two CRS that name the same datum: the point is not moved by it. Into another datum
  PROJ uses it: do not apply it yourself as well. Its accuracy is unknown, so the point is
  not clean.
- **Heights.** From a 2D CRS into a CRS with heights, the supplied z passes through and
  `Outcome.heightUntransformed` counts the point. From a CRS with heights or geocentric XYZ
  into a CRS with neither, a nonzero z counts if the operation moves the point or is a ballpark.
  Operations made up of conversions and null steps carry the height without a warning, as a
  GPS file's into WGS 84 / UTM. Between two 2D CRS, z is carried along without a warning.
  Arrays without `zs` supply no height. Use a destination with a height axis, such as
  `EPSG:2056+5728`, and check that its grid is available. A vertical CRS on its own is refused
  (`ProjAxisError`) unless `allowOtherAxes = true`.
- **Axes that say one thing and mean another.** ESRI:102470 to ESRI:102489 (the
  Cape_Lo and Hartebeesthoek94_Lo systems) state east, north, but their scale factor is -1:
  x runs west and y south. Any CRS with a negative scale factor is refused (`ProjAxisError`) unless
  `allowOtherAxes = true`; `sourceAxes` and `targetAxes` then still say east, north.
  `getEpsgMatches` suggests the EPSG CRS of the same system (EPSG:2055 for ESRI:102489): it gives
  the same numbers and states west, south, and needs `allowOtherAxes = true` too. For x east and
  y north in Hartebeesthoek94 there are "Hartebeesthoek94 / Inverted Lo17" to "Inverted Lo33"
  (EPSG:11296 to EPSG:11300 and EPSG:11303 to EPSG:11306; none for Lo15). They need no option and
  give the numbers of the ESRI systems negated. PROJ computes a negative scale factor only for a
  Transverse Mercator without a false easting or northing: with any other it computes no point,
  also with `allowOtherAxes = true`.
- **Epochs.** An epoch is a decimal year: `Coord.t`, or `epoch =` for a whole array, or
  `epochs` (one per point, with `zs`). A time-dependent operation without one runs at its
  reference epoch, and `Outcome.noEpoch` counts the point. A CRS cannot carry a coordinate
  epoch: a definition such as "ITRF2014@2010.0" is refused.
- **A CRS's own area.** `outsideCrs` flags a point outside every area that the source or the
  target CRS states. This catches points far outside a UTM zone even when PROJ's projection
  operation has a worldwide area. `refuseOutsideArea = true` refuses flagged points in either
  CRS as well as points outside the operation's area. Only `refuseOutsideArea` enables refusal
  for a CRS's own area.
  A flagged point ends `isClean` only when it is further outside than the area is wide or high
  (`farOutsideCrs`). For a system of a whole continent that margin is wide: Berlin with latitude
  and longitude swapped (x 52.5, y 13.4) stays clean from ETRS89 (EPSG:4258) to EPSG:3035
  (Europe), while `outsideCrs` counts it and `furthestOutsideCrs` gives about 2650 km. So do
  swapped coordinates in a zone where longitude and latitude are similar numbers (UTM zone 37N,
  EPSG:32637: x 45, y 38 for a place at 38 E 45 N). Look at these two when the order of the
  coordinates is in doubt.
  See [how CRS areas are checked](accuracy.md#per-call-the-outcome).
- **A place given in the wrong CRS.** `betterAt(p)` and `betterIn(xs, ys)` take points in the
  source CRS and refuse what is no place there. They cannot notice numbers that are a place, but
  another one. With a projected source, degrees passed by mistake lie beside its false origin:
  the list is empty, or tells of that place (x -99, y 30 from EPSG:26714, NAD27 / UTM zone 14N,
  is on the equator, and the list is empty). With a source in degrees, a longitude of any size is
  taken round the world. With a geocentric source every finite X, Y, Z is a place: nothing is
  noticed (`betterIn(xs, ys)`, which has no Z, is refused). `betterIn(box)` with a box that is no
  place, such as one with projected coordinates, NaN or latitudes beyond 90, gives an empty list.
  After a transform, ask `betterForLast`: it takes no point, so
  none can be given in the wrong CRS. `isBestAnywhere` needs no point either.
- **Codes.** A CRS without an identifier is never given one. `getEpsgMatches`
  [suggests EPSG codes](guide/find-a-crs.md#a-crs-without-a-code) for you to check.
- **Database.** PROJ 9.9.1 with EPSG dataset v13.108, fixed when you compile. A newer code
  needs a newer version of this package. `ctx.databaseMetadata("EPSG.VERSION")` tells which
  you have.

## What a program gets

- About 17 MiB added to an executable that makes and uses a transformer (16.9 MiB in a
  stripped Linux release build, 16.4 MiB on Windows), mostly the embedded database. The first
  use, in a program that makes a WGS 84 to UTM 14N transformer and moves one point, costs 62 ms of
  CPU time and 19 MiB of peak memory for the whole process (release build, Linux x86-64
  desktop computer, the smallest of 10 runs).
- Run-time dependencies on Linux: libstdc++, libm, libgcc_s and libc only.
- PROJ opens no file but the grid files below the directories you give (a link there only to
  a place that is below one of them too) and its own small files compiled into the library
  (`proj.ini`, init files such as `nad27`): not the working directory, `PROJ_DATA`,
  `PROJ_LIB`, `PROJ_AUX_DB`, PROJ's user directory, a PROJ installation, a path a PROJ string
  names elsewhere, or a `proj.db` or `proj.ini` anywhere. The test suite runs with decoys set
  and checks it: see [what the decoys prove](architecture.md#what-the-runners-decoys-prove).
- Not checked by the test suite, but by tracing the program's file calls on Linux: the SQLite
  inside is built to keep its temporary data in memory and to read no `/dev/urandom`, and
  PROJ is given its user directory, so nothing looks at `/var/tmp` or `$HOME` either.
- A grid file is checked when it is opened, and a damaged one counts as missing
  ([what you see then](guide/grids.md#a-damaged-file)). Noticed: an empty file of any format;
  under a `.tif` or `.tiff` name, a file that does not begin as a TIFF or BigTIFF, and one
  whose directories (also those below another one, SubIFDs, to a depth of eight), the values
  they point to, or strips or tiles reach beyond its end, as after a download that stopped.
  Not noticed: a file of the right length with wrong bytes inside. PROJ opens that one, and a
  point may fail (the error then names the grid files of its operation) or come out wrong. The
  older formats (`.gtx`, NTv2 `.gsb`) are judged by PROJ from their header alone: a cut one works
  where its data is there, and one found under an older name of a grid is not marked `damaged`.
  A repaired file is seen by a new context, or after `addGridDirectory`, by the transformers made
  after that. An older transformer keeps its operations, and its reports may then name nothing
  better.
- A grid that a PROJ string or WKT names with a leading `@` may be absent: PROJ then goes on
  without it, unshifted when no other grid of the list is there. The operation counts as one
  PROJ can run, so `betterAt`, `missingGridsAnywhere` and the like do not list the grid. The
  `grids` of `candidates` and `lastUsedOperation` do, under its name with the `@`: look there
  for `available` and `damaged`.
- Nothing is printed to stderr, even for a damaged GeoTIFF grid. Exceptions include
  PROJ's reason when it gives one. Importing `nimProjStatic` switches off libtiff's
  process-wide error and warning handlers, so a program that uses this copy of
  libtiff directly should set its own handlers after the import.

## Errors

What PROJ reports raises a `ProjError` subtype. `msg` says what was asked for and PROJ's
reason, and `code` is PROJ's error number (0 when it gave none). Catch `ProjError` for all of
them. An `AssertionDefect` is a programming error and is not caught by `CatchableError`.
`…` stands for the part that varies.

| Type | Message starts with | What it means | What to do |
|---|---|---|---|
| `ProjDefinitionError` | `cannot read CRS '…'` | PROJ cannot read the text, it describes something other than a CRS, or it matches only part of the name found and has no exact match | For bare digits write `EPSG:N`, such as `EPSG:4326`, and check that the code exists. `+init=epsg:N` is PROJ's old form and is refused: `EPSG:N` is the system as EPSG defines it, whose units can differ from those the old form gave. For `name is not whole`, use a code from the candidates. A PROJ string needs `+type=crs`. |
| `ProjOperationError` | `no operation from … to …`, then PROJ's reason and `(missing grid files: …; damaged grid files: …)` when operations lack them: at most five missing files, then `and N more`, and every damaged one | no operation between the two, or none the options allow (`onlyBest`, `allowBallpark`); or more than 32767 | check the pair and the options; [add the grid](guide/grids.md) the message names, or fetch a damaged one again |
| `ProjOperationError` | `no operation from … to …: PROJ cannot compute …` | PROJ knows operations between the two but can compute none: the method named, for a projection `as this CRS defines it` | no option helps: use another CRS for the same place, which [`findCrs`](guide/find-a-crs.md#searching-the-list) finds by name or place |
| `ProjOperationError` | `cannot list the operations` | PROJ's search for operations failed, or `newTransformer` got CRS of two celestial bodies | read PROJ's reason; use two CRS of the same body. If a report raised it, a later report tries again |
| `ProjOperationError` | `more than 32767 operations from …` | the full search found too many to index | give `newTransformer` an `area` |
| `ProjAxisError` | `…: its axes are not east, north`, `…: its third axis is not up`, `…: its angles are in …`, `…: its scale factor is negative` | x east, y north would be false for this CRS; when nothing follows `its scale factor is negative`, PROJ cannot compute it | use another CRS, or, unless PROJ cannot compute it, `allowOtherAxes = true` and read the [axes](guide/find-a-crs.md#axis-order-and-units) |
| `ProjTransformError` | `cannot transform (…)`, then `not a finite number` | NaN or infinity went in | check the input |
| `ProjTransformError` | `cannot transform (…)`, then `outside the area of use` | refused by `allowBallpark = false` or `refuseOutsideArea` | check the point and its x, y order, or relax the option |
| `ProjTransformError` | `cannot transform (…)`, then PROJ's reason and the grid files the operation read | outside the projection or a grid, a grid with wrong bytes inside, or a missing or damaged grid with `onlyBest` | Check the point and add any missing grid. If a named file may be damaged, compare its size with the published size and fetch it again. |
| `ProjTransformError` | `cannot transform bounds` | a non-finite edge, a sample outside the projection or refused by the options, or a rectangle PROJ cannot bound | check the edges, the options and PROJ's reason |
| `ProjTransformError` | `no scale factors in '…'` | `scaleFactors` at a place where the projection has no value (PROJ's reason follows); within 128 m of a place where the map ends, is cut or has a join, or where the scale changes too fast (`the map ends, is cut or is not smooth there`); nearer to a pole than 0.0029 degrees, 320 m (`nearer to a pole`); or a CRS whose projection method PROJ does not have (`PROJ cannot compute its projection method`), at every place | check the longitude and latitude; ask a little to the side of a cut, a join or a pole; for the last, use another CRS |
| `ProjTransformError` | `no longitude and latitude for (…)` | `betterAt` got a point that is no place in the source CRS (such as the result of the transform), or `betterIn(xs, ys)` only such points | give the points in the source CRS, as they are before the transform |
| `ProjTransformError` | `betterIn: X and Y without Z are no place …` | `betterIn(xs, ys)` with a geocentric source | use `betterAt` with X, Y and Z, `betterIn` with a box in degrees, or `betterForLast` after the transform |
| `ProjTransformError` | `betterForLast: no call before it, …` | nothing was transformed yet, or the last call got empty arrays | ask after transforming points or a rectangle |
| `ProjTransformError` | `betterForLast: cannot tell where any of the points …` | every point of the last call was NaN, infinite, beyond a pole or off the map, or was geocentric and came without z, or some were numbers so large that the map does not reach the edges of their box; or the last call refused its rectangle | check the input; give geocentric arrays with `zs` |
| `ProjThreadError` | `a PROJ object made on thread …` | an object used on another thread | one context per thread |
| `ProjError` | `cannot write '…' as …` | this WKT dialect cannot hold the CRS, or PROJ has no PROJ string for it | use `wkt2019` or `toProjJson` |
| `ProjError` | `'…' has no ellipsoid` | `ellipsoid` of a vertical or engineering CRS | ask a horizontal CRS |
| `ProjError` | `cannot list the CRS of '…'` | `crsCatalog` or `findCrs` could not read the database | read PROJ's reason |
| `ProjError` | `cannot take '…' apart` | `scaleFactors`, `geodesic`, `geodesicPoint` or `geodesicArea` got no horizontal part of a compound CRS, or no CRS out of a bound one, from PROJ | read PROJ's reason |
| `ProjError` | `PROJ could not create a context`, `PROJ refused the file access callbacks`, `cannot open the embedded PROJ database`, `PROJ could not allocate the CRS list parameters` | PROJ failed to set itself up | check free memory; with your own SQLite, check [that SQLite](native-build.md#the-programs-own-sqlite) |
| `ProjError` | `the SQLite linked into this program …` | with `-d:nimProjStaticExternalSqlite`, your SQLite does not suit PROJ | build it thread-safe, 3.11 or newer |
| `ValueError` | `grid directory does not exist: …` | the folder named is not there | name an existing folder |
| `ValueError` | `newTransformer: an empty Crs` | a default or moved-from `Crs` was passed | make it with `newCrs` |
| `ValueError` | `newTransformer: the two CRS come from different contexts`, `newTransformer: a CRS comes from another context than the one it is called on` | plain `newTransformer`: CRS of two contexts; `ctx.newTransformer`: a CRS of another context | make both CRS with the context you call it on |
| `ValueError` | `scaleFactors needs a projected CRS` | the CRS is geographic, geocentric, vertical or of another kind without a map; a derived projected CRS (a site grid laid over a UTM zone) is not measured either | pass the CRS the map's x and y are in, such as a UTM zone |
| `ValueError` | `scaleFactors needs a finite longitude and a latitude from -90 to 90` | NaN, infinity or a latitude beyond a pole went in | check the input, longitude first |
| `ValueError` | `geodesic needs a geographic CRS`, `geodesicPoint needs a geographic CRS`, `geodesicArea needs a geographic CRS` | the CRS is projected, geocentric, vertical, planetocentric (its latitude is not the geodetic one) or derived (its angles may count on a turned ellipsoid) | transform to a non-derived geographic CRS and give geodetic latitude, east-positive longitude first and north-positive latitude second |
| `ValueError` | `… needs a finite longitude and a latitude from -90 to 90`, `geodesicPoint needs a finite azimuth and distance` | NaN, infinity or a latitude beyond a pole went in | check the input, longitude first |
| `ValueError` | `geodesicArea needs longitude and latitude arrays of equal length`, `geodesicArea needs at least three ring vertices` | the arrays differ in length or the ring has fewer than three vertices excluding an explicit closing point | give one longitude and one latitude for each of at least three vertices |
| `ValueError` | `coordinate arrays of different lengths: …` | `x`, `y`, `z`, `epochs` or `used` differ in length | give arrays of one length |
| `ValueError` | `bounds: …` | an axis has reversed limits outside a longitude-degree crossing, or `densify` is outside 0 to 10000 | give ordered limits on that axis and a supported density |
| `ValueError` | `findCrs needs words or a place` | the words are blank and no place was given | give words, a place or both |
| `ValueError` | `findCrs: not a longitude and latitude: (…)` | the place is NaN or infinite, or its latitude is beyond 90 | give degrees, `x` longitude and `y` latitude |
| `OSError` | (from the system) | the current directory cannot be read, when a grid folder is added | run from a readable directory |
| `AssertionDefect` | `use of a default or moved-from …`, `use of an empty Crs` | an object that holds nothing was used | fix the code; `isNil` tells such an object |

The array forms do not raise for a point that fails: they give +Inf (NaN stays NaN) and count
it in `Outcome.failed`.

A compile can also stop. The package's own messages start with `nimProjStatic:`;
the rows after the first leave out that prefix.

| Message starts with | What to do |
|---|---|
| `'=copy' is not available for type <…>`, `'=dup' is not available for type <…>` (a `ProjContext` or a `Transformer`) | pass it as a parameter, or `move` it from a `var`. Make one context per thread |
| `compile with --mm:orc (the default since Nim 2.0) or --mm:arc` | remove the `--mm` or `--gc` setting from the command line or the nim.cfg, or set `--mm:orc` or `--mm:arc` (`--mm:atomicArc` works too) |
| `only Linux, Windows and macOS are supported` | compile for one of those systems |
| `vcc is unsupported for Windows. Use MinGW GCC or llvm-mingw Clang.` | [choose a Windows compiler](guide/windows.md#on-windows) |
| `clang-cl is unsupported for Windows. Use MinGW GCC or llvm-mingw Clang.` | [choose a Windows compiler](guide/windows.md#on-windows) |
| `32-bit Windows is unsupported. Use the 64-bit Nim for x86-64.` | [install 64-bit Nim](guide/windows.md#on-windows) |
| `no finished build of this recipe for …` | run the command it names, or drop `-d:nimProjStaticNoAutoBuild`. On Windows itself: [bring or download the library](guide/windows.md#on-windows) |
| `on Windows there is no way to get the libraries for …` | build them on a computer of that kind and name the folder with `-d:nimProjStaticDir` |
| `… holds no finished build of this recipe` (an archive's name) | [report it](https://github.com/xrfez/nimProjStatic/issues); until then [bring the library](guide/windows.md#on-windows) |
| `… holds no finished build of this recipe` (a folder on Windows) | move or delete the named folder, then compile again |
| `-d:nimProjStaticDir=… is a relative path` | write an absolute path: [one build for several projects](native-build.md#one-build-for-several-projects) |
| `NIMPROJSTATIC_BUILD_ROOT=… is a relative path` | write an absolute path: [the native build](native-build.md) |
| `getting the native PROJ failed` | read the output it shows and see [the native build](native-build.md#when-it-runs), for Windows itself [on a Windows computer](native-build.md#on-a-windows-computer) |
| `the native build script cannot be used`, `the native build script reported no directory` | read the output it shows; `sh` is needed |
| `the native build in … is not a finished build` | build it again: [the native build](native-build.md) |

## Common mistakes

Each pair shows the mistake in a comment and the right form as code.

```nim
import nimProjStatic

let ctx = newProjContext()
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")

# Axis order. Wrong: Coord(x: 30.5, y: -99.5), latitude first.
discard t.transform(Coord(x: -99.5, y: 30.5)) # longitude first

# A point outside the area of use. Wrong: taking any result as good.
discard t.transform(Coord(x: 10.0, y: 50.0)) # Europe, outside WGS 84 / UTM zone 14N
doAssert t.lastOutcome.outsideCrs == 1 and not t.lastOutcome.isClean
let shift =
  ctx.newTransformer("EPSG:4267", "EPSG:4269", refuseOutsideArea = true,
    allowBallpark = false)
doAssertRaises(ProjTransformError):
  discard shift.transform(Coord(x: 10.0, y: 50.0)) # a datum shift is bounded

# Ignoring the Outcome. Wrong: discard t.transform(xs, ys)
var xs = [-99.5, 0.0]
var ys = [30.5, 200.0] # latitude 200
let o = t.transform(xs, ys)
doAssert o.failed == 1 and not o.isClean
doAssert xs[1] == Inf

# A missing grid taken for an exact result. Wrong: a transform, and nothing asked.
let nad = ctx.newTransformer("EPSG:4267", "EPSG:4269")
let p = Coord(x: -99.0, y: 30.0)
discard nad.transform(p)
doAssert nad.lastOutcome.isClean # clean does not mean best
doAssert not nad.isBestAnywhere # ask this
doAssert nad.betterForLast.missingGrids.len > 0 # which grids, for the points just transformed

# A transformer used on another thread. Wrong: passing t to the thread.
proc work() {.thread.} =
  let own = newProjContext()
  let mine = own.newTransformer("EPSG:4326", "EPSG:32614")
  discard mine.transform(Coord(x: -99.5, y: 30.5))

var thread: Thread[void]
createThread(thread, work)
joinThread(thread)

# Arrays of different lengths. Wrong: two x and one y.
var two = [-99.0, -98.0]
var one = [30.0]
doAssertRaises(ValueError):
  discard t.transform(two, one)
```
