# The accuracy report

PROJ chooses, for every point, an operation among those it can run, and says nothing about
it. Three things can make that choice much worse than the caller thinks:

- **A missing grid.** The operation PROJ would prefer needs a grid file that is not in the
  search path, or that is there but damaged (empty, not a grid, cut short: it is refused when
  opened, see [the grids guide](guide/grids.md#a-damaged-file)): PROJ drops it and uses the
  next one. For NAD27 to NAD83 in Texas, NADCON with
  `us_noaa_conus.tif` is stated at 0.15 m; the fallback through WGS 84 is stated at 11 m and,
  at the test point, differs from the grid's result by 2.18 m.
- **A point outside every area of use.** PROJ then uses a ballpark operation (datum
  differences ignored), or, when ballparks are refused, the first operation that needs no
  grid, wherever that operation is meant for: a European point through a North American
  datum shift. This package refuses the latter with `allowBallpark = false`.
- **A time-dependent operation without an epoch.** PROJ runs it at the operation's
  reference epoch.

The report also flags missing height axes: a 2D source supplies no height in its own CRS, and
a 2D destination has no place for one. [Limits](limits.md) says what to use instead.

## Per call: the `Outcome`

Every array transform returns an `Outcome`. Point and rectangle transforms record one in
`lastOutcome`.

| field | counts the points |
|---|---|
| `points`, `failed` | in the call; not transformed (+Inf or NaN out, or an exception) |
| `ballpark` | transformed by a ballpark operation |
| `outsideArea` | outside the stated area of use of the operation used; refused, and failed too, with `allowBallpark = false` where that was PROJ's last resort, or with `refuseOutsideArea` |
| `outsideCrs` | outside every area of use that the source or target CRS states, including points refused for it by `refuseOutsideArea`; a point refused for the operation's area is not judged here |
| `farOutsideCrs` | of `outsideCrs`, those further outside than the area is wide (west, east) or high (south, north) |
| `furthestOutsideCrs` | not a count: about how many metres outside its CRS's area the furthest point of `outsideCrs` is; 0 when none is outside |
| `noEpoch` | through a time-dependent operation, with no epoch given (`Coord.t`, `epoch`, `epochs`) |
| `heightUntransformed` | successful points with z supplied from a 2D CRS into a CRS with heights. Also counts nonzero z from a CRS with heights or geocentric XYZ into a CRS with neither if the operation moves the point or is a ballpark |
| `unknownAccuracy` | through an operation whose accuracy is not stated |
| `worstAccuracy` | the worst stated accuracy, in metres, of the operations used |
| `operation`, `mixed` | not counts: the index in `candidates` of the operation every transformed point used; -1 when none was transformed or they used more than one (`mixed`); -2 for an operation not among the candidates (not seen) |

`transformBounds` and `inverseBounds` use PROJ for the extent and replay its samples to
record their operations and apply the transformer's refusals. With the default `densify = 21`
the report covers 88 perimeter points and, when PROJ samples the grid inside, another 440
points. When PROJ includes a pole by testing it in the opposite direction, the contributing
probe also counts. A pole exactly on an edge does not count as inside the rectangle.
An identity extent still reports its perimeter. The interior cost grows quadratically with
`densify`. The report describes the samples, with z set to zero and no epoch supplied.

A failed or refused sample raises `ProjTransformError` with the first failing sample's x and y,
the number of samples that failed or were refused, and the total sampled. A refusal for a CRS's
own area names that CRS and gives its code when available. `lastOutcome` reports the audited
samples. A non-finite edge or a wrapped input that PROJ cannot sample records a single failure
before sampling. A rectangle that PROJ refuses after every sample passed adds one point and one
failure, so the outcome is never clean. Invalid arguments that raise `ValueError` leave the
previous outcome in place.
See [map rectangles](guide/getting-started.md#map-rectangles) for examples of splitting a window
at the antimeridian and allowing for sampling error.

A lone conversion between two CRS without an added datum shift (`+towgs84`, `+nadgrids`,
TOWGS84) reports 0.0 m when PROJ gives no accuracy.
This includes a WGS 84 map projection defined with a PROJ string.

`isClean` is true when no point failed and the counts from `ballpark` to `unknownAccuracy` are
0, except `outsideCrs`: a point a little outside the area of its CRS is clean. The array forms
with a `used` array give the operation of each point (an index in `candidates`, -1 for a point
that failed or was refused, -2 for an operation not among the candidates, which is not seen:
PROJ chooses from the same search): `t.candidates[used[i]]` is point i's when `used[i]` is not
negative. `lastUsedOperation` is the last point's (none when it failed).

The operation used is the one PROJ itself reports switching to (at its debug log level,
whenever it changes, also on a point that then fails), so it costs nothing per point: a
million points NAD27 to NAD83 take 0.29 s against PROJ's own 0.24 s. The test suite checks it
point by point against PROJ's own record (`proj_trans_get_last_used_operation`), over 20 000
random points mixed with points that fail, for three pairs of CRS, with and without grids and
ballparks, in both directions.

"Outside the stated area" uses the operation's area of use (a box in degrees) as a bounding
box in the CRS of the point, computed as PROJ computes it when it chooses (the world is
unbounded, as in PROJ). When PROJ found more than one operation, it chooses by these boxes,
so an operation used outside its box is PROJ's last resort; `allowBallpark = false` refuses
those points. When PROJ found one operation, it uses it everywhere and looks at no area: such
points count in `outsideArea` but are refused only with `refuseOutsideArea = true`.

`outsideCrs` counts a point outside every area that one of the two CRS states (a compound
CRS: its horizontal part; a bound CRS: its base). It is judged in degrees when a side is in
degrees from Greenwich. Otherwise the areas' bounding boxes in the CRS's own coordinates are
used, and a point in such a box but not in the area is missed. Not judged: a CRS that states
no area, or the world, and, with neither side in degrees from Greenwich, one not projected
with axes east, north. `refuseOutsideArea = true` refuses a point flagged by `outsideCrs`.
A point call raises `ProjTransformError` naming the CRS and gives its code when available.
An array call writes +Inf and `used[i] = -1` when `used` is supplied, and counts the point
in both `failed` and `outsideCrs`. Operation-area refusals are counted in `outsideArea`; they
come first, and such a point is not held against the areas of the two CRS.
`allowBallpark = false` alone still accepts points flagged by `outsideCrs`.

A survey that runs over the edge of its UTM zone is normal work, and its coordinates are good
there. So `outsideCrs` counts from the edge, and `isClean` asks for `farOutsideCrs`: the points
beyond a margin as wide as the area itself on the west and the east, and as high on the south
and the north, in degrees. UTM zone 14N states 102 W to 96 W, so a point at 90.1 W is clean and
one at 89.9 W is not. For a CRS that states several areas, a point within the margin of one of
them is not far outside; with both CRS judged, far outside one of them is enough.
`furthestOutsideCrs` is the distance to the nearest edge of the nearest area, on a sphere of the
Earth's size (within 1 %); when a point is outside both CRS, the larger distance counts.
`refuseOutsideArea = true` has no margin: it refuses from the edge, and a refused point counts
in these two fields too. The margin cannot be set; to judge by another one, use
`furthestOutsideCrs`. [What the margin does not see](limits.md#what-it-cannot-do).

## Per place: better operations a missing grid or an uncomputable method keeps out

A `Transformer` keeps the list of operations PROJ considered (`candidates`), each with its
name, PROJ pipeline, stated accuracy (`Option[float]`, metres), whether it is a ballpark,
whether PROJ can run it, whether it depends on time, the grids it needs (found or not, with
PROJ's download URL) and its area of use.

An operation `u` is **better at a place** when PROJ cannot run it, it is not a ballpark, and
where `u`'s area of use meets the place:

- `u`'s stated accuracy is strictly better than that of every operation PROJ can run whose
  area of use contains that part of the place (operations without a stated accuracy, and
  ballparks, do not count), or no such operation exists;
- or, when `u`'s accuracy is not stated, no operation PROJ can run (other than a ballpark)
  covers that part at all.

Equal accuracy is not better: PROJ ranks NADCON5 (`NAD27 to NAD83 (7)`) above NADCON (`(1)`),
both stated at 0.15 m, so with only the NADCON grid nothing is reported, while
`onlyBest = true` (PROJ's own rule: the first-ranked operation or nothing) still refuses those
points and names the NADCON5 grid.

PROJ withholds an operation when a grid file is missing or damaged, or when it cannot
compute the method, and the two can come together. A missing or damaged grid: the report
names the file, and `missingGrids` gives its address when known. An empty `definition`
means PROJ cannot compute the method; then no grid helps, also when one is listed; only
another pair of systems does.

| | |
|---|---|
| `betterForLast` | better somewhere in the input extent of the last point, array or rectangle transform |
| `betterAt(p)` | better at the point `p`, given in the source CRS, as before the transform |
| `betterIn(box)`, `betterIn(xs, ys)` | better somewhere in a box in degrees, or in the bounding box of points given in the source CRS |
| `betterAnywhere` | better somewhere in the transformer's `area`, or anywhere in the world when none was given |
| `isBestAnywhere` | `betterAnywhere` is empty |
| `missingGrids(ops)`, `missingGridsAnywhere` | the grids those need, each once: its name, its address when known, and for a file that is there but was refused, `damaged` and its `path` |

Without an `area`, "anywhere" is the world: NAD27 to NAD83 with the CONUS grid present still
lists the Alaska and Canada operations, which says nothing about work in Texas. Ask
`betterForLast`, `betterIn` or `betterAt` for the place of the work, or make the transformer with an `area`.

Ask `isBestAnywhere` first: it needs no point, and when it is true there is nothing more to ask.
After a transform, `betterForLast` needs no point either: each call remembers the box of the points
it was given, in the CRS they came in, so it can be asked after a survey was transformed in place
and after `inverse`. Points that failed or were refused are in the box when they are a place: one
refused for want of a grid (`onlyBest`) is the one to ask about. NaN, infinity, a latitude beyond
90, numbers off the map, and a geocentric X, Y from arrays without z are left out; when nothing is
left, or nothing was transformed yet, it raises `ProjTransformError`. Numbers so large that the map
does not reach them can leave it unable to tell where the other points are; it raises the same error
then. It judges one box in longitude and latitude that holds all the points. The list is built to
lack none of the operations for the place of each point in the CRS it came in, but it can hold more:
for places between points far apart, or between longitudes written as 179 and -179. When the box in
the CRS of the points goes beyond the edge of the map, or the map bends too sharply along an edge of
it, the whole world is judged. Points right beside a pole can bring the list of the whole world
too: the longitude turns too fast there.

`betterAt(p)` and `betterIn(xs, ys)` need the points as they are before the transform.
`transform(xs, ys)` changes the arrays in place, so ask before it, or keep a copy. An empty
list means that nothing better was found, so what is no place raises `ProjTransformError`
instead: for `betterAt` a point without a longitude and latitude, or with a latitude beyond 90;
for `betterIn(xs, ys)` points of which none is a place, and any points of a geocentric source,
since X and Y without Z are no place. Points that are no place among others
are left out, and empty arrays give an empty list.
[What is not noticed](limits.md#what-it-cannot-do).

## How the candidates are found

The same search `proj_create_crs_to_crs` makes, run twice through `proj_create_operations`:

1. with operations needing a missing grid dropped
   (`PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID`): what PROJ chooses from when
   it transforms (without `onlyBest`). A missing grid can bring in other routes (NAD27 to
   NAD83 then goes through WGS 84). This one runs when the transformer is made, and its
   operations take the first places in `candidates`, in its order.
2. with every grid PROJ's database knows counted as present
   (`PROJ_GRID_AVAILABILITY_KNOWN_AVAILABLE`): how PROJ ranks operations when it may
   download grids, and what it chooses from with `onlyBest`; the best operations, whether
   their grids are here or not. This is the **full search**. Its operations not already
   listed are appended, in PROJ's ranking, the first time a report needs them (`candidates`,
   `betterForLast`, `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`,
   `missingGridsAnywhere`), or
   when the transformer is made with `onlyBest`. It only appends: an index handed out by a
   transform (`used`, `Outcome.operation`) names the same operation before and after, and
   transforms give the same results before and after it. If it fails, the call that needed
   it raises `ProjOperationError` and the next one tries again.

Both use the area of interest passed to `newTransformer` and the same spatial criterion
(partial intersection) and ballpark setting as the transformation itself. Each runs once per
transformer; grids added to the context later need a new transformer. The full search looks for
grids in the folders the context had when the transformer was made, whenever it runs.

The full search is the expensive one: making a transformer from EPSG:4979 (WGS 84, 3D) to
EPSG:9518 (WGS 84 + EGM2008 height) takes 0.12 s, and its first report 3.6 s more (PROJ
combines every geoid model it knows; release build, EPSG v13.108); NAD27 to NAD83, 0.25 s and
0.13 s; WGS 84 to UTM, 0.03 s and 0.02 s. Writing the pipelines of the candidates costs 6 to
9 ms.

## How PROJ picks per point

Among the operations it can run whose area of use (as a bounding box in the source CRS)
holds the point, PROJ takes the one with the best stated accuracy, and between equals the
one with the smallest area; if it fails for the point PROJ retries with the next, twice.
A ballpark operation's area is the world, so it holds every point
and is taken when nothing better does. When no area holds the point (no ballpark, as with
`allowBallpark = false`), PROJ uses the first operation that needs no grid, wherever that is
meant for: `outsideArea`, refused here with `allowBallpark = false`. With one operation PROJ
does none of this. Operation names are PROJ's for the CRS
with normalized axes, so they include its axis order steps ("axis order change (2D) + NAD27
to NAD83 (1) + axis order change (2D)").
