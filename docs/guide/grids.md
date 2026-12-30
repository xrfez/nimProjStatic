# A more accurate result with a grid file

Some datum shifts are stored in grid files. Without the file, PROJ uses a coarser operation.
This package tells you which file is missing. It never downloads one.

## The example

It transforms NAD27 / Texas Central to NAD83 / Texas Central (ftUS). Save it and run it with no
argument to see what is missing. Then put the grid in a folder and pass the folder as the
argument.

```nim
import std/[options, os]
import nimProjStatic

let point = Coord(x: 2_100_000.0, y: 500_000.0) # US survey feet

# 1. No grid folder: which operation ran, and what a grid would give.
let ctx = newProjContext()
let coarse = ctx.newTransformer("EPSG:32039", "EPSG:2277")
discard coarse.transform(point)
echo coarse.lastUsedOperation.get.name
echo "stated accuracy: ", coarse.lastOutcome.worstAccuracy
for g in coarse.betterAt(point).missingGrids:
  echo "missing: ", g.name, " ", g.url
doAssert coarse.lastOutcome.worstAccuracy == some(11.0)

# 2. With onlyBest, no fallback: the point is refused.
let strict = ctx.newTransformer("EPSG:32039", "EPSG:2277", onlyBest = true)
doAssertRaises(ProjTransformError):
  discard strict.transform(point)

# 3. With the folder that holds the grid.
if paramCount() == 1:
  let withGrids = newProjContext([paramStr(1)])
  let fine = withGrids.newTransformer("EPSG:32039", "EPSG:2277")
  let p = fine.transform(point)
  echo p.x, " ", p.y
  echo "stated accuracy: ", fine.lastOutcome.worstAccuracy
  for g in fine.lastUsedOperation.get.grids:
    echo "used: ", g.path
```

## What comes out

With no argument:

```text
Inverse of Texas CS27 Central zone + NAD27 to WGS 84 (6) + Inverse of NAD83 to WGS 84 (1) + SPCS83 Texas Central zone (US survey foot)
stated accuracy: some(11.0)
missing: us_noaa_nadcon5_nad27_nad83_1986_conus.tif https://cdn.proj.org/us_noaa_nadcon5_nad27_nad83_1986_conus.tif
missing: us_noaa_conus.tif https://cdn.proj.org/us_noaa_conus.tif
```

Either file helps. With a folder that holds `us_noaa_conus.tif`, three more lines follow:

```text
2396470.0273476876 10342578.602240587
stated accuracy: some(0.15)
used: /home/me/grids/us_noaa_conus.tif
```

The repository has that file in `tests/data/grids/`. Its path on your machine is printed.

## Step by step

1. **Find the name.** Ask `isBestAnywhere` first. It needs no point, and when it is true no
   missing grid would give a better result. Otherwise ask `betterForLast` after the transform:
   it lists the operations that a missing grid keeps out, or whose `definition` is empty (no
   grid helps, also when one is listed), for the points just transformed, also
   when the arrays were changed in place ([below](#after-a-survey)). For another place there are
   `betterAt(point)`, `betterIn(box)` and `betterIn(xs, ys)`, with points in the source CRS, as
   they are before the transform, and `betterAnywhere`. `missingGrids` gives each file's name and, when PROJ knows it, its download address.
   [The accuracy report](../accuracy.md) says what "better" means.
2. **Get the file** yourself from that address. Keep its name. Skip a file that only operations
   with an empty `definition` ask for: PROJ cannot compute those with it either.
3. **Name the folder:** `newProjContext(["/home/me/grids"])`, or `ctx.addGridDirectory(dir)`
   on a `var` context. Only these folders are searched.
4. **Make a new transformer.** A transformer keeps the operations it chose when it was made,
   and its reports do not count grids from folders added since.
5. **Check that it was used:** `lastUsedOperation.get.grids` has the path of each grid, and
   `lastOutcome.worstAccuracy` the stated accuracy.

## After a survey

`transform(xs, ys)` writes the result over the points. `betterForLast` still knows where they
were:

```nim
import nimProjStatic

let ctx = newProjContext()
let t = ctx.newTransformer("EPSG:32039", "EPSG:2277")
var xs = [2_100_000.0, 2_200_000.0, 2_150_000.0]
var ys = [500_000.0, 600_000.0, 550_000.0]
doAssert t.transform(xs, ys).failed == 0
for g in t.betterForLast.missingGrids:
  echo "missing: ", g.name
doAssert t.betterForLast.missingGrids.len > 0
```

It answers for one box round all the points of the last call, so points far apart can bring in
grids for places between them.

## `onlyBest`

`onlyBest = true` refuses to fall back. The point is refused unless PROJ's first-ranked
operation can run. The array forms count it in `failed` and give +Inf.

First-ranked is PROJ's order, not only the stated accuracy. For this pair PROJ ranks NADCON5
above NADCON, and both are stated at 0.15 m. So with only `us_noaa_conus.tif`, `onlyBest` still
refuses the point, and the message names `us_noaa_nadcon5_nad27_nad83_1986_conus.tif`.

## A damaged file

A download that stopped half way, an empty file or a saved error page under the grid's name
is not used. The file is checked when it is opened: if it is empty, is named `.tif` or `.tiff`
and does not begin as a TIFF, or is a GeoTIFF shorter than its own table of contents says, it
counts as missing. PROJ then looks in the next folder you named, and uses a good copy there.
With none, every report lists the grid with the missing ones, and its `GridUse` has
`damaged == true` and the `path` of the file that was refused:

```nim
import nimProjStatic

let ctx = newProjContext() # name your grid folders here
let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
for g in t.missingGridsAnywhere:
  if g.damaged:
    echo "fetch again: ", g.path, " from ", g.url
  else:
    echo "missing: ", g.name, " ", g.url
```

Delete the file, fetch it again and compare its size with the published one. Then make a new
context, or add a folder to this one: a context asks for each file once and remembers the
answer until a folder is added. [The limits](../limits.md#what-a-program-gets) say what the
check cannot see.

## What can go wrong

- The folder does not exist: `ValueError`, from `newProjContext` or `addGridDirectory`.
- The file is still listed as missing: it is not in a named folder under that name, or it is
  there and `damaged`.
- `newTransformer` raises `no operation from … to …`: with `allowBallpark = false` or
  `onlyBest`, every operation left may need a grid. The message names the first five missing
  files and how many more there are, and every damaged one.
- The result did not change: the transformer was made before the folder was added.
- A link in a grid folder points outside every grid folder: PROJ does not see the file.
- `betterAt` or `betterIn` raises `no longitude and latitude for (…)`: it got the result of the
  transform. Give the point as it was before, or ask `betterForLast`.
- `betterIn(xs, ys)` raises `X and Y without Z are no place`: the source CRS is geocentric. Ask
  `betterForLast` after the transform, `betterAt` with X, Y and Z, or `betterIn` with a box.
- `betterAnywhere` still lists grids: without an `area` it judges the whole world. Ask
  `betterForLast`, or `betterAt` or `betterIn` for the place of the work.
- `betterForLast` raises `no call before it, or the last one had no points`: transform first.

The messages are in [the error table](../limits.md#errors).
