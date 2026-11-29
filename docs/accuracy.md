# The accuracy report

PROJ chooses, for every point, the operation it thinks best among those it can run. When the
operation it would prefer needs a grid file that is not in the search path, PROJ drops that
operation and uses the next one, without telling the caller. The next one is often much
coarser: for NAD27 to NAD83 in Texas, NADCON with `us_noaa_conus.tif` is stated at 0.15 m; the
fallback through WGS 84 is stated at 11 m and, at the test point, differs from the grid's
result by 2.18 m.

A `Transformer` therefore keeps, besides PROJ's own transformation object, the list of
operations PROJ considered, and exposes:

| | |
|---|---|
| `candidates` | every operation found from the source to the target CRS (within the area of interest, if given), each with its name, PROJ pipeline, stated accuracy (`Option[float]`, metres), whether it is a ballpark, whether PROJ can run it, the grids it needs (found or not, with PROJ's download URL), and its area of use |
| `skippedBetter` | the candidates PROJ cannot run for want of a grid that no runnable candidate matches |
| `missingGrids` | the grids those need, each once |
| `isBestAvailable` | `skippedBetter.len == 0` |
| `lastUsedOperation` | the operation PROJ used for the last point transformed, with its accuracy |

## How the candidates are found

The same search `proj_create_crs_to_crs` makes, run twice through `proj_create_operations`:

1. with every grid PROJ's database knows counted as present
   (`PROJ_GRID_AVAILABILITY_KNOWN_AVAILABLE`), which is how PROJ ranks operations when it may
   download grids: the best operations, whether their grids are here or not;
2. with operations needing a missing grid dropped
   (`PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID`), which is what PROJ runs with
   when the network is off. A missing grid can bring in other routes (NAD27 to NAD83 then
   goes through WGS 84), and those are added.

Both use the area of interest passed to `newTransformer` and the same spatial criterion
(partial intersection) and ballpark setting as the transformation itself. The search runs
once, when the transformer is made; grids added to the context later need a new
transformer.

## When a skipped operation counts as better

An operation `u` is listed in `skippedBetter` when PROJ cannot run it, it is not a
ballpark, and no operation `a` that PROJ can run

- is not a ballpark and has a stated accuracy,
- has an area of use that contains `u`'s (both known; across the antimeridian only when
  equal),
- and is at least as accurate (`a.accuracy <= u.accuracy`, or `u`'s accuracy unknown).

So an operation is not reported when a runnable one at least as good covers everywhere it
applies; it is reported when it would be better somewhere, or when that cannot be told
(unknown areas count as not covered). A transformer over a large area (NAD27 to NAD83 over
all of North America) lists every regional grid missing; pass an `area` to narrow it to
where the data is.

This is judged on stated accuracy, not on PROJ's ranking. PROJ ranks NADCON5 (`NAD27 to
NAD83 (7)`) above NADCON (`(1)`), both stated at 0.15 m: with only the NADCON grid present
`isBestAvailable` is true, while `onlyBest = true` (PROJ's own rule: the first-ranked
operation or nothing) still refuses those points and names the NADCON5 grid.

## Per point

PROJ picks the operation per point, by area of use; a point outside every operation's area
gets the first one that needs no grid. `lastUsedOperation` tells which was used for the last
point transformed (for an array, the last element). Ask after each point that matters.
