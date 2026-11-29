## Transforming coordinates between two CRS, and saying how well.
##
## **Axis order.** Every coordinate here is in the order x, y, z with x the
## longitude or easting and y the latitude or northing, whatever order the CRS
## itself defines (EPSG:4326 is latitude first; here it is longitude first).
## Units are the CRS's own: degrees for a geographic CRS, its linear unit
## (metre, US survey foot, ...) for a projected one; z is the ellipsoidal or
## vertical height in the CRS's vertical unit, metres when it has none.
##
## **Accuracy is never silent.** PROJ picks, for each point, the best
## operation it can run. When a grid file that a better operation needs is
## missing, PROJ falls back to a coarser one without a word: NAD27 to NAD83 in
## Texas without `us_noaa_conus.tif` moves points by about 2 m against the
## grid's result. A `Transformer` therefore lists the operations PROJ
## considered (`candidates`), the better ones it could not use for want of a
## grid (`skippedBetter`, `missingGrids`), and after a transform the operation
## it really used (`lastUsedOperation`), each with its stated accuracy.

import std/[options, sequtils]
import private/[abi, core]
import errors, context, crs

type
  Coord* = object
    ## A position: x is longitude or easting, y latitude or northing, z the
    ## height (0 when not used).
    x*, y*, z*: float

  LonLatBox* = object
    ## An area in degrees of longitude and latitude. `west > east` crosses the
    ## antimeridian.
    west*, south*, east*, north*: float

  GridUse* = object
    ## A grid file an operation needs.
    name*: string ## the file name PROJ looks for, such as "us_noaa_conus.tif"
    path*: string ## where it was found; "" when it is missing
    packageName*: string ## the PROJ-data package that holds it, when PROJ knows
    url*: string ## where PROJ's CDN offers it, when PROJ knows
    available*: bool ## found in the context's grid directories
    openLicense*: bool ## PROJ's database records an open licence for it
    directDownload*: bool ## `url` is a direct download of this file

  Operation* = object
    ## A coordinate operation from the source CRS to the target CRS.
    name*: string ## its name, such as "NAD27 to NAD83 (1)"
    definition*: string ## PROJ pipeline string; "" when PROJ cannot write one
    accuracy*: Option[float] ## stated accuracy in metres; none when unknown
    ballpark*: bool ## a ballpark operation: datum differences ignored,
                    ## errors of metres to hundreds of metres
    available*: bool ## PROJ can run it (every grid it needs is found)
    grids*: seq[GridUse] ## the grid files it needs
    areaName*: string ## the name of its area of use
    area*: Option[LonLatBox] ## its area of use; none when unknown

  OpHandle = object
    ctx: CtxRef
    pj: ptr PJ

  Transformer* = object
    ## Transforms coordinates from one CRS to another, through the best
    ## operation PROJ can run for each point. Cannot be copied (move it).
    ## Belongs to the thread of the context its CRS were made with.
    h: OpHandle
    source, target: Crs
    candidates, skipped: seq[Operation]

proc `=destroy`(h: OpHandle) =
  if h.pj != nil:
    proj_destroy(h.pj) # before the context it was made with
  `=destroy`(h.ctx)

proc `=wasMoved`(h: var OpHandle) =
  h.pj = nil
  `=wasMoved`(h.ctx)

proc `=copy`(dst: var OpHandle; src: OpHandle) {.error.}
proc `=dup`(src: OpHandle): OpHandle {.error.}

proc `=copy`*(dst: var Transformer; src: Transformer) {.error.}
proc `=dup`*(src: Transformer): Transformer {.error.}

# ------------------------------------------------------------ describing --

func cstr(s: cstring): string {.inline.} =
  if s == nil: "" else: $s

func finite(v: float): bool {.inline.} =
  # False for NaN and both infinities (PROJ's HUGE_VAL).
  v - v == 0.0

proc gridsOf(c: CtxRef; op: ptr PJ): seq[GridUse] =
  let n = proj_coordoperation_get_grid_used_count(c.handle, op)
  for i in 0'i32 ..< n:
    var shortName, fullName, packageName, url: cstring
    var direct, open, avail: cint
    if proj_coordoperation_get_grid_used(c.handle, op, i, addr shortName,
        addr fullName, addr packageName, addr url, addr direct, addr open,
        addr avail) != 0:
      result.add GridUse(name: cstr(shortName), path: cstr(fullName),
        packageName: cstr(packageName), url: cstr(url), available: avail != 0,
        openLicense: open != 0, directDownload: direct != 0)

proc operationOf(c: CtxRef; op: ptr PJ): Operation =
  let acc = proj_coordoperation_get_accuracy(c.handle, op)
  var w, s, e, n: cdouble
  var areaName: cstring
  let hasArea = proj_get_area_of_use(c.handle, op, addr w, addr s, addr e,
    addr n, addr areaName) != 0
  result = Operation(
    name: cstr(proj_get_name(op)),
    definition: cstr(proj_as_proj_string(c.handle, op, PJ_PROJ_5, nil)),
    accuracy: if acc >= 0: some(float(acc)) else: none(float),
    ballpark: proj_coordoperation_has_ballpark_transformation(c.handle, op) != 0,
    available: proj_coordoperation_is_instantiable(c.handle, op) != 0,
    grids: gridsOf(c, op),
    areaName: cstr(areaName))
  # PROJ gives -1000 for a bound it does not know.
  if hasArea and w > -1000 and s > -1000 and e > -1000 and n > -1000:
    result.area = some(LonLatBox(west: w, south: s, east: e, north: n))
  c.clearLog() # a pipeline PROJ cannot write is logged, and is not a failure

func covers(a, b: LonLatBox): bool =
  # a contains b. Boxes across the antimeridian only when they are equal.
  if a.west > a.east or b.west > b.east:
    result = a == b
  else:
    result = a.west <= b.west and a.east >= b.east and a.south <= b.south and
      a.north >= b.north

func supersedes(a, u: Operation): bool =
  # a, which PROJ can run, is at least as good as u everywhere u applies.
  result = a.available and not a.ballpark and a.accuracy.isSome and
    a.area.isSome and u.area.isSome and a.area.get.covers(u.area.get) and
    (u.accuracy.isNone or a.accuracy.get <= u.accuracy.get)

func superseded(u: Operation; candidates: seq[Operation]): bool =
  for a in candidates:
    if a.supersedes(u):
      return true
  false

func skippedOf(candidates: seq[Operation]): seq[Operation] =
  # The operations PROJ cannot run, not ballpark, that no runnable operation
  # supersedes: PROJ would have used them where they apply.
  for u in candidates:
    if not u.available and not u.ballpark and not u.superseded(candidates):
      result.add u

func hasName(ops: seq[Operation]; name: string): bool =
  for o in ops:
    if o.name == name:
      return true
  false

proc searchOperations(c: CtxRef; source, target: Crs; area: Option[LonLatBox];
    allowBallpark: bool; grids: PROJ_GRID_AVAILABILITY_USE;
    into: var seq[Operation]) =
  # Appends the operations proj_create_operations finds for source -> target
  # with the options proj_create_crs_to_crs uses, skipping names already in.
  let f = proj_create_operation_factory_context(c.handle, nil)
  if f == nil:
    raise failure(ProjOperationError, "cannot list the operations", c,
      proj_context_errno(c.handle))
  proj_operation_factory_context_set_allow_ballpark_transformations(c.handle, f,
    cint(allowBallpark))
  if area.isSome:
    let a = area.get
    proj_operation_factory_context_set_area_of_interest(c.handle, f, a.west,
      a.south, a.east, a.north)
  proj_operation_factory_context_set_spatial_criterion(c.handle, f,
    PROJ_SPATIAL_CRITERION_PARTIAL_INTERSECTION)
  proj_operation_factory_context_set_grid_availability_use(c.handle, f, grids)
  let list = proj_create_operations(c.handle, source.pj, target.pj, f)
  proj_operation_factory_context_destroy(f)
  if list == nil:
    raise failure(ProjOperationError, "cannot list the operations", c,
      proj_context_errno(c.handle))
  try:
    for i in 0'i32 ..< proj_list_get_count(list):
      let op = proj_list_get(c.handle, list, i)
      if op != nil:
        try:
          if not into.hasName(cstr(proj_get_name(op))):
            into.add operationOf(c, op)
        finally:
          proj_destroy(op)
  finally:
    proj_list_destroy(list)

proc candidatesOf(c: CtxRef; source, target: Crs; area: Option[LonLatBox];
    allowBallpark: bool): seq[Operation] =
  # What proj_create_crs_to_crs chooses from: first every operation with the
  # grids PROJ knows counted as present, in PROJ's ranking; then those it
  # finds when it drops the operations with a missing grid (a missing grid
  # can bring in other routes, such as through WGS 84).
  searchOperations(c, source, target, area, allowBallpark,
    PROJ_GRID_AVAILABILITY_KNOWN_AVAILABLE, result)
  searchOperations(c, source, target, area, allowBallpark,
    PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID, result)

proc normalized(c: CtxRef; crs: Crs; what: string): Crs =
  # crs with its axes in longitude/easting, latitude/northing order.
  let pj = proj_normalize_for_visualization(c.handle, crs.pj)
  if pj == nil:
    raise failure(ProjOperationError, what, c, proj_context_errno(c.handle))
  result = toCrs(c, pj)

# ------------------------------------------------------------ creating --

proc newTransformer*(source, target: Crs; area = none(LonLatBox);
    allowBallpark = true; onlyBest = false): Transformer =
  ## A transformer from `source` to `target`, which must come from the same
  ## context. `area` narrows the operations to those whose area of use
  ## meets it (and the accuracy report with them). `allowBallpark = false`
  ## refuses ballpark operations. `onlyBest = true` refuses to fall back: a
  ## point for which the best operation cannot run fails (`transform` raises,
  ## the array form gives Inf), and creating fails when there is only one
  ## operation and it cannot run. Raises `ProjOperationError` when there is
  ## no operation, `ValueError` for an empty `Crs` or CRS of two contexts.
  ##
  ## The grids are looked up now: a grid directory added to the context later
  ## needs a new transformer.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = newTransformer(ctx.newCrs("EPSG:4326"), ctx.newCrs("EPSG:32614"))
    let p = t.transform(Coord(x: -99.0, y: 30.0)) # longitude, latitude
    doAssert abs(p.x - 500_000.0) < 1e-6          # on the central meridian
    doAssert t.isBestAvailable
  if source.isNil or target.isNil:
    raise newException(ValueError, "newTransformer: an empty Crs")
  let c = source.ctxOf
  if target.ctxOf != c:
    raise newException(ValueError,
      "newTransformer: the two CRS come from different contexts")
  c.clearLog()
  let what = "no operation from " & $source & " to " & $target
  # The operations run between the CRS with normalized axes, so their names
  # and accuracies are PROJ's own.
  let src = normalized(c, source, what)
  let dst = normalized(c, target, what)
  let candidates = candidatesOf(c, src, dst, area, allowBallpark)
  let skipped = skippedOf(candidates)
  var pa: ptr PJ_AREA = nil
  if area.isSome:
    let a = area.get
    pa = proj_area_create()
    proj_area_set_bbox(pa, a.west, a.south, a.east, a.north)
  let opts = allocCStringArray([
    if allowBallpark: "ALLOW_BALLPARK=YES" else: "ALLOW_BALLPARK=NO",
    if onlyBest: "ONLY_BEST=YES" else: "ONLY_BEST=NO"])
  let pj = proj_create_crs_to_crs_from_pj(c.handle, src.pj, dst.pj, pa, opts)
  deallocCStringArray(opts)
  if pa != nil:
    proj_area_destroy(pa)
  if pj == nil:
    raise failure(ProjOperationError, what, c, proj_context_errno(c.handle))
  c.clearLog()
  result = Transformer(h: OpHandle(ctx: c, pj: pj), source: source,
    target: target, candidates: candidates, skipped: skipped)

proc newTransformer*(ctx: ProjContext; source, target: string;
    area = none(LonLatBox); allowBallpark = true; onlyBest = false): Transformer =
  ## A transformer between the CRS that `source` and `target` describe (see
  ## `newCrs`). Raises `ProjDefinitionError` for a definition PROJ cannot
  ## read, else as the other `newTransformer`.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    doAssert abs(t.transform(Coord(x: 1.0, y: 0.0)).x - 111_319.49) < 0.01
  result = newTransformer(ctx.newCrs(source), ctx.newCrs(target), area,
    allowBallpark, onlyBest)

# ------------------------------------------------------------ reporting --

proc source*(t: Transformer): Crs {.inline.} =
  ## The CRS coordinates are transformed from.
  t.source

proc target*(t: Transformer): Crs {.inline.} =
  ## The CRS coordinates are transformed to.
  t.target

proc candidates*(t: Transformer): lent seq[Operation] {.inline.} =
  ## Every operation PROJ considered from `source` to `target` (within the
  ## area of interest, if one was given), best first as PROJ ranks them,
  ## including those it cannot run (`available == false`). For each point PROJ
  ## uses the first available one whose area of use holds the point.
  t.candidates

proc skippedBetter*(t: Transformer): lent seq[Operation] {.inline.} =
  ## The operations PROJ would have used where they apply but cannot run,
  ## because a grid file is missing (see their `grids`), and that no
  ## operation PROJ can run matches: none with an area of use covering theirs
  ## and an accuracy as good. Empty when the transformer is the best PROJ
  ## knows over its whole area. Ballpark operations are never listed.
  t.skipped

proc isBestAvailable*(t: Transformer): bool {.inline.} =
  ## True when no better operation was skipped for a missing grid
  ## (`skippedBetter` is empty).
  t.skipped.len == 0

proc missingGrids*(t: Transformer): seq[GridUse] =
  ## The grid files missing for the operations in `skippedBetter`, each once,
  ## in that order. Put one in a grid directory of the context
  ## (`addGridDirectory`) and make a new transformer to use it.
  for op in t.skipped:
    for g in op.grids:
      if not g.available and not result.anyIt(it.name == g.name):
        result.add g

proc lastUsedOperation*(t: Transformer): Option[Operation] =
  ## The operation PROJ used for the last point transformed (the last of an
  ## array), with its accuracy; none before the first transform. Points far
  ## apart may use different operations: ask after each point that matters.
  let op = proj_trans_get_last_used_operation(t.h.pj)
  if op == nil:
    result = none(Operation)
  else:
    try:
      result = some(operationOf(t.h.ctx, op))
    finally:
      proj_destroy(op)

# --------------------------------------------------------- transforming --

proc transformPoint(t: Transformer; p: Coord; dir: PJ_DIRECTION): Coord =
  var c: PJ_COORD
  c.v = [p.x, p.y, p.z, Inf] # no time, as proj_trans_generic without one
  t.h.ctx.clearLog()
  proj_errno_reset(t.h.pj)
  let r = proj_trans(t.h.pj, dir, c)
  if not (finite(r.v[0]) and finite(r.v[1]) and finite(r.v[2])):
    let what = "cannot transform (" & $p.x & ", " & $p.y & ", " & $p.z & ")" &
      (if dir == PJ_INV: " backwards" else: "")
    if not (finite(p.x) and finite(p.y) and finite(p.z)):
      t.h.ctx.clearLog()
      raise (ref ProjTransformError)(msg: what & ": not a finite number")
    raise failure(ProjTransformError, what, t.h.ctx, proj_errno(t.h.pj))
  result = Coord(x: r.v[0], y: r.v[1], z: r.v[2])

proc transform*(t: Transformer; p: Coord): Coord =
  ## `p` in the target CRS. Raises `ProjTransformError` when PROJ cannot
  ## transform it (outside the projection's or every operation's domain, a
  ## NaN or infinite coordinate in).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let p = t.transform(Coord(x: -99.0, y: 0.0))
    doAssert abs(p.x - 500_000.0) < 1e-6 and abs(p.y) < 1e-6
  transformPoint(t, p, PJ_FWD)

proc inverse*(t: Transformer; p: Coord): Coord =
  ## `p`, given in the target CRS, back in the source CRS. Raises
  ## `ProjTransformError` as `transform` does.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let p = t.inverse(Coord(x: 500_000.0, y: 0.0))
    doAssert abs(p.x + 99.0) < 1e-9 and abs(p.y) < 1e-9
  transformPoint(t, p, PJ_INV)

proc transformArrays(t: Transformer; dir: PJ_DIRECTION;
    x, y: var openArray[float]; hasZ: bool; z: ptr float; nz: int): int =
  if x.len != y.len or (hasZ and nz != x.len):
    raise newException(ValueError, "coordinate arrays of different lengths: " &
      $x.len & ", " & $y.len & (if hasZ: ", " & $nz else: ""))
  if x.len == 0:
    return 0
  let n = csize_t(x.len)
  let step = csize_t(sizeof(float))
  t.h.ctx.clearLog()
  proj_errno_reset(t.h.pj)
  discard proj_trans_generic(t.h.pj, dir, addr x[0], step, n, addr y[0], step, n,
    z, (if hasZ: step else: 0), (if hasZ: n else: 0), nil, 0, 0)
  t.h.ctx.clearLog() # each failed point is logged; the count says how many
  proj_errno_reset(t.h.pj)
  result = 0
  for i in 0 ..< x.len:
    if not (finite(x[i]) and finite(y[i])):
      inc result

proc transform*(t: Transformer; x, y: var openArray[float]): int =
  ## Transforms the points (`x[i]`, `y[i]`) in place, with z = 0, and returns
  ## how many could not be transformed. Such a point comes out as +Inf
  ## (PROJ's HUGE_VAL) in x and y, or NaN for a NaN in. Allocates nothing.
  ## Raises `ValueError` when `x` and `y` differ in length.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var xs = [-99.0, -99.0, 0.0]
    var ys = [0.0, 10.0, 200.0] # latitude 200 cannot be transformed
    doAssert t.transform(xs, ys) == 1
    doAssert abs(xs[0] - 500_000.0) < 1e-6
    doAssert xs[2] == Inf
  transformArrays(t, PJ_FWD, x, y, false, nil, 0)

proc transform*(t: Transformer; x, y, z: var openArray[float]): int =
  ## As the two-array `transform`, with heights `z` transformed too (a point
  ## that fails comes out as +Inf in z as well).
  transformArrays(t, PJ_FWD, x, y, true, (if z.len > 0: addr z[0] else: nil), z.len)

proc inverse*(t: Transformer; x, y: var openArray[float]): int =
  ## As the two-array `transform`, from the target CRS back to the source.
  transformArrays(t, PJ_INV, x, y, false, nil, 0)

proc inverse*(t: Transformer; x, y, z: var openArray[float]): int =
  ## As the three-array `transform`, from the target CRS back to the source.
  transformArrays(t, PJ_INV, x, y, true, (if z.len > 0: addr z[0] else: nil), z.len)
