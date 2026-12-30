## Transforming coordinates between two CRS, and saying how well.
##
## **Axis order and units.** Every coordinate here is x, y, z in the order
## PROJ's "normalized for visualization" form of the CRS gives: longitude or
## easting first, latitude or northing second, whatever order the CRS itself
## defines (EPSG:4326 is latitude first; here it is longitude first). A
## geographic CRS is in degrees, a projected one in its own linear unit
## (metre, US survey foot, ...), z in the CRS's vertical unit (metres when it
## has none) and a geocentric CRS is X, Y, Z in metres. A CRS whose
## normalized axes are not east, north (and up), or whose angles are not in
## degrees (south-oriented Krovak EPSG:2065, grads EPSG:4807), is refused
## with `ProjAxisError` unless `newTransformer` is given `allowOtherAxes`;
## `sourceAxes` and `targetAxes` then say what the coordinates are. So is a
## projected CRS with a negative scale factor. In ESRI:102470 to ESRI:102489
## (the Cape_Lo and Hartebeesthoek94_Lo systems) the axes say east, north, and
## `sourceAxes` and `targetAxes` repeat it, but x runs west and y south.
##
## **Accuracy is never silent.** PROJ picks, for each point, an operation it
## can run, and falls back without a word when the best one needs a grid
## file that is missing (NAD27 to NAD83 in Texas without `us_noaa_conus.tif`
## moves points by about 2 m against the grid's result), when the point lies
## outside the area of use of every operation (it then uses a ballpark
## operation, or the first operation that needs no grid, anywhere), or when
## the operation depends on time and no epoch is given (it then runs at the
## operation's reference epoch). Here:
##
## * every transform returns (arrays) or records (`lastOutcome`, points and rectangles) an
##   `Outcome`: how many points failed, how many went through a ballpark
##   operation, outside the operation's or either CRS's area of use, through a
##   time-dependent one without an epoch, kept their height untransformed,
##   or used an operation of unknown accuracy, and the worst stated accuracy
##   used; the array forms can also give the operation used for each point;
## * `candidates` lists the operations PROJ chooses from, and `betterForLast`,
##   `betterIn`, `betterAt` and `betterAnywhere` the ones it cannot run, for a
##   missing grid or a method it cannot compute, that would be strictly more
##   accurate at a place. An empty `definition` means PROJ cannot compute the
##   method; then no grid helps, also when one is listed; only another pair of
##   systems does.

import std/[math, options, sequtils, strutils]
import private/[abi, box, core]
import errors, context, crs

export box.LonLatBox

const NoEpoch* = Inf
  ## The `t` of a `Coord`, or the `epoch` of an array transform, when no
  ## epoch is given (PROJ's convention).

type
  Coord* = object
    ## A position: x is longitude or easting, y latitude or northing, z the
    ## height (0 when not used), t the epoch as a decimal year (such as
    ## 2024.5) for an operation that depends on time; `NoEpoch` (the
    ## default) when not given.
    x*, y*, z*: float
    t*: float = NoEpoch

  Bounds* = object
    ## A 2D rectangle in the transformer's axis order and CRS units.
    ## In longitude degrees, `minX > maxX` crosses the antimeridian.
    minX*, minY*, maxX*, maxY*: float

  GridUse* = object ## A grid file an operation needs.
    name*: string
      ## the file name PROJ looks for, such as "us_noaa_conus.tif", or the path
      ## a PROJ string gives; with a leading @ when the string marks the grid
      ## as one that may be absent
    path*: string ## where it was found; "" when it is missing
    packageName*: string ## the PROJ-data package that holds it, when PROJ knows
    url*: string ## where PROJ's CDN offers it, when PROJ knows
    available*: bool ## found in the context's grid directories, and not `damaged`
    damaged*: bool
      ## found at `path` but refused when opened: empty, not a TIFF under a
      ## .tif name, or cut short. It counts as missing (`available` is false)
    openLicense*: bool ## PROJ's database records an open licence for it
    directDownload*: bool ## `url` is a direct download of this file

  Operation* = object
    ## A coordinate operation from the source CRS to the target CRS (both
    ## normalized, so PROJ names it with its axis order steps, such as "axis
    ## order change (2D) + NAD27 to NAD83 (1) + axis order change (2D)").
    name*: string ## its name
    definition*: string
      ## PROJ pipeline string; "" when PROJ cannot write one, and then it cannot
      ## run the operation (`available` is false)
    accuracy*: Option[float]
      ## Stated accuracy in metres. If PROJ gives none, 0.0 for a lone conversion
      ## between two CRS without an added datum shift (`+towgs84`, `+nadgrids`,
      ## TOWGS84). Otherwise none means unknown.
    ballpark*: bool
      ## a ballpark operation: datum differences ignored,
      ## errors of metres to hundreds of metres
    available*: bool ## PROJ can run it (every grid it needs is found)
    timeDependent*: bool ## its result depends on the epoch (`Coord.t`)
    grids*: seq[GridUse] ## the grid files it needs
    areaName*: string ## the name of its area of use
    area*: Option[LonLatBox] ## its area of use; none when unknown

  Outcome* = object
    ## What happened to the points of one transform call. The counts are of
    ## points and overlap (a point can be both `ballpark` and
    ## `heightUntransformed`). A failed point counts in `failed` and, when
    ## refused for its area, in `outsideArea` or `outsideCrs`. `isClean` judges
    ## them together.
    ##
    ## A point outside the area of use of every other operation PROJ can run
    ## gets a ballpark operation, whose area is the world, when there is one
    ## (`ballpark`), else PROJ's last resort, the first operation that needs
    ## no grid, wherever that is meant for (`outsideArea`).
    points*: int ## points in the call
    failed*: int ## not transformed: +Inf (or NaN) out, or an error raised
    ballpark*: int ## transformed by a ballpark operation
    outsideArea*: int
      ## outside the stated area of use of the operation
      ## used (its bounding box in the CRS of the point,
      ## computed as PROJ does): transformed so, or refused
      ## (`allowBallpark = false` where PROJ chose that
      ## operation as its last resort, `refuseOutsideArea`)
    outsideCrs*: int
      ## outside every area of use the source or the target CRS
      ## states (a compound CRS: its horizontal part; a bound CRS:
      ## its base), once per point, including points refused for it by
      ## `refuseOutsideArea`; a point refused for the operation's
      ## area is not judged here. Not judged: a CRS that states no area, or
      ## the world, and, with neither side in degrees from
      ## Greenwich, one not projected with axes east, north.
    farOutsideCrs*: int
      ## of `outsideCrs`, those too far outside for `isClean`:
      ## further west or east than the area is wide, or further
      ## south or north than it is high, in degrees, from every
      ## area that CRS states
    furthestOutsideCrs*: float
      ## about how far outside (metres) the furthest point of
      ## `outsideCrs` is: to the nearest edge of its CRS's nearest
      ## area, on a sphere of the Earth's size (within 1 %);
      ## 0 when no point is outside
    noEpoch*: int
      ## by a time-dependent operation, without an epoch: at the
      ## operation's reference epoch
    heightUntransformed*: int
      ## successful points with z supplied from a 2D CRS into a CRS with
      ## heights. Also counts nonzero z from a CRS with heights or geocentric
      ## XYZ into a CRS with neither if the operation moves the point or is a
      ## ballpark. To convert the height, use a destination with heights such
      ## as `EPSG:2056+5728` and check its grid.
    unknownAccuracy*: int ## by an operation of unknown stated accuracy
    worstAccuracy*: Option[float]
      ## the worst stated accuracy (metres) of the
      ## operations used; none when none is known
    operation*: int
      ## the index in `candidates` of the operation every
      ## transformed point used; -1 when none was transformed
      ## or `mixed`; -2 when PROJ used an operation that is not
      ## among the candidates (not seen: PROJ chooses from the
      ## same search), counted in `unknownAccuracy`
    mixed*: bool ## the points used more than one operation

  OpHandle = object
    ctx: CtxRef
    pj: ptr PJ

  TransformState = object
    # What the transform calls update, behind a ref so that they take the
    # transformer as it is.
    current: int # the candidate PROJ is on (-1 before the first point)
    lastIndex: int # the operation of the last point; -1: none or failed
    last: Outcome
    lastSide: int # the last call's points came in on: 0 source, 1 target
    lastBox: InputBox # their box: those that are a place
    lastPlace: array[3, float] # one of them, when the call was of arrays
    refusedRectangle: bool # the last call refused its rectangle before sampling it
    refusedSource: bool # which CRS caused the most recent CRS refusal
    lonLat: array[2, OpHandle] # source, target -> longitude, latitude
    lonLatMade: array[2, bool]
    boxes: array[2, seq[CrsBox]] # per candidate: its area in source, target
    crsAreas: array[2, CrsArea] # the source's and target's own
    ops: seq[Operation] # the candidates: what PROJ holds, then the full search
    onlyConverts: seq[bool] # parallel to ops
    better: seq[Operation] # betterAnywhere, once complete
    complete: bool # the full search has run
    knownFound: int # how many operations PROJ's full search found
    unsupportedMethod: string # what PROJ cannot compute; "" when it can compute all

  CrsBox = object
    # An area of use in a CRS's own coordinates, as PROJ
    # computes it to choose operations (src/crs_to_crs.cpp, reproject_bbox):
    # one box, two when the area crosses the antimeridian, none when it is
    # the world, which PROJ does not bound (a latitude of 91 is in it).
    made: bool
    n: int
    box: array[2, array[4, float]] # minx, miny, maxx, maxy

  CrsAreaKind {.pure.} = enum
    # Where the points are held against a CRS's own areas.
    unmade # not known before the first point judged
    unchecked
    sourceDegrees
    targetDegrees
    projectedArea

  CrsArea = object
    kind: CrsAreaKind
    stated: seq[LonLatBox] # the areas the CRS states
    geographic, projected: seq[CrsBox] # one for each of them

  Transformer* = object
    ## Transforms coordinates from one CRS to another, through the operation
    ## PROJ chooses for each point. Cannot be copied (move it). Belongs to the
    ## thread of the context its CRS were made with.
    h: OpHandle
    source, target: Crs
    normal: array[2, Crs] # source, target, normalized
    axes: array[2, seq[Axis]] # of normal
    degrees: array[2, bool] # normal is longitude, latitude in degrees
    geocentric: array[2, bool] # normal is geocentric
    heightMissing: array[2, bool] # by input side, the output needs a height
    heightDropped: array[2, bool] # by input side, the output cannot hold a height
    area: Option[LonLatBox]
    allowBallpark: bool
    refuseOutside: bool # refuseOutsideArea
    areaJudged: bool # PROJ chooses among operations by area
    fixed: int # the only operation PROJ can use, else -1
    gridDirCount: int # how many the context had: those the full search sees
    st: ref TransformState

proc `=destroy`(h: OpHandle) =
  if h.pj != nil:
    proj_destroy(h.pj) # before the context it was made with
  `=destroy`(h.ctx)

proc `=wasMoved`(h: var OpHandle) =
  h.pj = nil
  `=wasMoved`(h.ctx)

proc `=copy`(dst: var OpHandle, src: OpHandle) {.error.}
proc `=dup`(src: OpHandle): OpHandle {.error.}

proc `=copy`*(dst: var Transformer, src: Transformer) {.error.}
  ## A `Transformer` cannot be copied: move it.

proc `=dup`*(src: Transformer): Transformer {.error.}
  ## A `Transformer` cannot be copied: move it.

const world = LonLatBox(west: -180, south: -90, east: 180, north: 90)

# ------------------------------------------------------------ describing --

func finite(v: float): bool {.inline.} =
  # False for NaN and both infinities (PROJ's HUGE_VAL).
  v - v == 0.0

func gridFile(name: string): string =
  # The file a grid's name in an operation stands for: PROJ marks a grid that
  # may be absent with one leading @.
  if name.startsWith('@'):
    name.substr(1)
  else:
    name

proc gridsOf(c: CtxRef, op: ptr PJ): seq[GridUse] =
  let n = proj_coordoperation_get_grid_used_count(c.handle, op)
  for i in 0'i32 ..< n:
    var shortName, fullName, packageName, url: ptr ConstChar
    var direct, open, avail: cint
    if proj_coordoperation_get_grid_used(
      c.handle,
      op,
      i,
      addr shortName,
      addr fullName,
      addr packageName,
      addr url,
      addr direct,
      addr open,
      addr avail,
    ) != 0:
      let name = cstr(shortName)
      let file = name.gridFile
      var path = cstr(fullName)
      if file.len < name.len:
        # PROJ looked for a file with the @ in its name. A grid its database
        # does not know has only the one name to look for.
        if proj_grid_get_info_from_database(
          c.handle,
          file.cstring,
          addr fullName,
          addr packageName,
          addr url,
          addr direct,
          addr open,
          addr avail,
        ) != 0:
          path = cstr(fullName)
        else:
          path = c.findGrid(file)
          avail = cint(path.len > 0)
      # A file refused when it was opened is missing for PROJ; the context
      # knows where it lies.
      let refused =
        if avail == 0:
          c.damagedPath(file)
        else:
          ""
      result.add GridUse(
        name: name,
        path: if refused.len > 0: refused else: path,
        packageName: cstr(packageName),
        url: cstr(url),
        available: avail != 0,
        damaged: refused.len > 0,
        openLicense: open != 0,
        directDownload: direct != 0,
      )

proc statedAreas(c: CtxRef, crs: Crs): seq[LonLatBox] =
  # The area of each usage of crs (EPSG:3021 has two); empty when one of them
  # has none or the world: crs is then meant for anywhere.
  for usage in 0'i32 ..< proj_get_domain_count(crs.pj):
    let a = statedArea(c, crs.pj, usage, nil).get(world)
    if a == world:
      return @[]
    result.add a

proc onlyConverts(ctx: ptr PJ_CONTEXT, op: ptr PJ, ballpark: bool): bool =
  let kind = proj_get_type(op)
  if ballpark:
    result = false
  elif kind == PJ_TYPE_CONCATENATED_OPERATION:
    result = true
    for i in 0.cint ..< proj_concatoperation_get_step_count(ctx, op):
      let step = proj_concatoperation_get_step(ctx, op, i)
      result = onlyConverts(
        ctx, step, proj_coordoperation_has_ballpark_transformation(ctx, step) != 0
      )
      proj_destroy(step)
      if not result:
        break
  else:
    # PROJ describes WGS 84 3D to 2D as a null offset, a transformation.
    result =
      kind == PJ_TYPE_CONVERSION or
      cstr(proj_as_proj_string(ctx, op, PJ_PROJ_5, nil.ConstCStringArray)) ==
      "+proj=noop"

proc failedMethod(c: CtxRef, op: ptr PJ): string =
  # What of op, which has no pipeline, PROJ cannot compute: the method of the
  # first such step. A projection's method may work with other parameters
  # (Mercator (variant A): EPSG:3395 does, EPSG:3752 does not).
  result = cstr(proj_get_name(op))
  if proj_get_type(op) == PJ_TYPE_CONCATENATED_OPERATION:
    for i in 0.cint ..< proj_concatoperation_get_step_count(c.handle, op):
      let step = proj_concatoperation_get_step(c.handle, op, i)
      defer:
        proj_destroy(step)
      if cstr(proj_as_proj_string(c.handle, step, PJ_PROJ_5, nil.ConstCStringArray)).len ==
          0:
        result = failedMethod(c, step)
        return
  else:
    var name = cast[ptr ConstChar](proj_get_name(op))
    discard proj_coordoperation_get_method_info(c.handle, op, addr name, nil, nil)
    result = cstr(name)
    if proj_get_type(op) == PJ_TYPE_CONVERSION:
      result.add " as this CRS defines it"

proc operationOf(
    c: CtxRef, op: ptr PJ, hasBoundCrs: bool
): tuple[operation: Operation, onlyConverts: bool] =
  let acc = proj_coordoperation_get_accuracy(c.handle, op)
  let ballpark = proj_coordoperation_has_ballpark_transformation(c.handle, op) != 0
  result.onlyConverts = onlyConverts(c.handle, op, ballpark)
  var areaName: ptr ConstChar
  let area = statedArea(c, op, 0, addr areaName) # the one PROJ judges it by
  result.operation = Operation(
    name: cstr(proj_get_name(op)),
    definition:
      cstr(proj_as_proj_string(c.handle, op, PJ_PROJ_5, nil.ConstCStringArray)),
    accuracy:
      if acc >= 0:
        some(float(acc))
      elif not hasBoundCrs and proj_get_type(op) == PJ_TYPE_CONVERSION:
        some(0.0)
      else:
        none(float),
    ballpark: ballpark,
    available: proj_coordoperation_is_instantiable(c.handle, op) != 0,
    timeDependent:
      proj_coordoperation_requires_per_coordinate_input_time(c.handle, op) != 0,
    grids: gridsOf(c, op),
    areaName: cstr(areaName),
    area: area,
  )
  c.clearLog() # a pipeline PROJ cannot write is logged, and is not a failure

func hasName(ops: seq[Operation], name: string): bool =
  for o in ops:
    if o.name == name:
      return true
  false

proc searchOperations(
    c: CtxRef,
    source, target: Crs,
    area: Option[LonLatBox],
    allowBallpark: bool,
    grids: PROJ_GRID_AVAILABILITY_USE,
    into: var seq[Operation],
    onlyConverts: var seq[bool],
    unsupportedMethod: var string,
): int {.discardable.} =
  # Appends the operations proj_create_operations finds for source -> target
  # with the options proj_create_crs_to_crs uses, skipping names already in;
  # returns how many PROJ found (names repeated or not). One without a pipeline
  # is listed too, and unsupportedMethod says what PROJ cannot compute of it.
  let f = proj_create_operation_factory_context(c.handle, nil)
  if f == nil:
    raise failure(
      ProjOperationError, "cannot list the operations", c, proj_context_errno(c.handle)
    )
  proj_operation_factory_context_set_allow_ballpark_transformations(
    c.handle, f, cint(allowBallpark)
  )
  if area.isSome:
    let a = area.get
    proj_operation_factory_context_set_area_of_interest(
      c.handle, f, a.west, a.south, a.east, a.north
    )
  proj_operation_factory_context_set_spatial_criterion(
    c.handle, f, PROJ_SPATIAL_CRITERION_PARTIAL_INTERSECTION
  )
  proj_operation_factory_context_set_grid_availability_use(c.handle, f, grids)
  let list = proj_create_operations(c.handle, source.pj, target.pj, f)
  proj_operation_factory_context_destroy(f)
  if list == nil:
    raise failure(
      ProjOperationError, "cannot list the operations", c, proj_context_errno(c.handle)
    )
  result = int(proj_list_get_count(list))
  let hasBoundCrs =
    proj_get_type(source.pj) == PJ_TYPE_BOUND_CRS or
    proj_get_type(target.pj) == PJ_TYPE_BOUND_CRS
  try:
    for i in 0'i32 ..< int32(result):
      let op = proj_list_get(c.handle, list, i)
      if op != nil:
        try:
          if not into.hasName(cstr(proj_get_name(op))):
            let candidate = operationOf(c, op, hasBoundCrs)
            if candidate.operation.definition.len == 0:
              unsupportedMethod = failedMethod(c, op)
              c.clearLog()
            onlyConverts.add candidate.onlyConverts
            into.add candidate.operation
        finally:
          proj_destroy(op)
  finally:
    proj_list_destroy(list)

proc normalized(c: CtxRef, crs: Crs, what: string): Crs =
  # crs with its axes in longitude/easting, latitude/northing order.
  let pj = proj_normalize_for_visualization(c.handle, crs.pj)
  if pj == nil:
    raise failure(ProjOperationError, what, c, proj_context_errno(c.handle))
  result = toCrs(c, pj)

# --------------------------------------------------------------- places --

func areaOf(op: Operation): LonLatBox {.inline.} =
  # PROJ uses an operation of unknown area anywhere.
  if op.area.isSome: op.area.get else: world

func bestStated(ops: seq[Operation], place: LonLatBox): Option[float] =
  # The best stated accuracy of the runnable, non-ballpark operations whose
  # area of use contains place (one box, not crossing the antimeridian).
  for a in ops:
    if a.available and not a.ballpark and a.accuracy.isSome and a.areaOf.covers(place):
      if result.isNone or a.accuracy.get < result.get:
        result = a.accuracy
  # (an operation of unknown accuracy cannot be compared)

func anyRunnable(ops: seq[Operation], place: LonLatBox): bool =
  for a in ops:
    if a.available and not a.ballpark and a.areaOf.covers(place):
      return true
  false

func betterAt(u: Operation, ops: seq[Operation], place: LonLatBox): bool =
  # u, not runnable, is strictly better than every runnable operation where
  # it applies in place (a box not crossing the antimeridian).
  let (u1, u2) = parts(u.areaOf)
  for part in [some(u1), u2]:
    if part.isSome and part.get.meets(place):
      let here = common(part.get, place)
      let best = bestStated(ops, here)
      if u.accuracy.isSome:
        if best.isNone or u.accuracy.get < best.get:
          return true
      elif not anyRunnable(ops, here):
        # Unknown accuracy, but nothing runnable and not a ballpark covers it.
        return true
  false

func betterIn(ops: seq[Operation], place: LonLatBox): seq[Operation] =
  let (p1, p2) = parts(place)
  for u in ops:
    if not u.available and not u.ballpark and
        (u.betterAt(ops, p1) or (p2.isSome and u.betterAt(ops, p2.get))):
      result.add u

# ---------------------------------------------------------------- axes --

func hasUp(axes: seq[Axis]): bool =
  for a in axes:
    if a.direction == "up":
      return true
  false

func isDegree(a: Axis): bool =
  abs(a.unitFactor - PI / 180) < 1e-12

proc isLonLatDegrees(c: CtxRef, crs: Crs, axes: seq[Axis]): bool =
  # A geographic CRS in longitude, latitude degrees from Greenwich, whose
  # coordinates are already what areas of use are given in.
  let kind = proj_get_type(crs.pj)
  result =
    (kind == PJ_TYPE_GEOGRAPHIC_2D_CRS or kind == PJ_TYPE_GEOGRAPHIC_3D_CRS) and
    axes.len >= 2 and axes[0].direction == "east" and axes[0].isDegree and
    axes[1].direction == "north" and axes[1].isDegree
  if result:
    let pm = proj_get_prime_meridian(c.handle, crs.pj)
    if pm != nil:
      var lon, factor: cdouble
      var unit: ptr ConstChar
      if proj_prime_meridian_get_parameters(
        c.handle, pm, addr lon, addr factor, addr unit
      ) != 0:
        result = lon == 0
      proj_destroy(pm)
  c.clearLog()

proc horizontal(c: CtxRef, crs: Crs): Crs =
  let kind = proj_get_type(crs.pj)
  if kind == PJ_TYPE_COMPOUND_CRS:
    let sub = proj_crs_get_sub_crs(c.handle, crs.pj, 0)
    if sub != nil:
      result = horizontal(c, toCrs(c, sub))
  elif kind == PJ_TYPE_BOUND_CRS:
    let base = proj_get_source_crs(c.handle, crs.pj)
    if base != nil:
      result = horizontal(c, toCrs(c, base))
  else:
    result = crs

type NegativeScale = enum
  noNegativeScale
  axesTurned # PROJ computes it: x runs west and y south
  notComputed # PROJ computes no point with it

proc isTransverseMercator(c: CtxRef, conversion: ptr PJ): bool =
  # By its EPSG code, or by its name in WKT that gives no code.
  var name, authority, code: ptr ConstChar = nil
  result = false
  if proj_coordoperation_get_method_info(
    c.handle, conversion, addr name, addr authority, addr code
  ) != 0:
    result =
      (cstr(authority) == "EPSG" and cstr(code) == "9807") or
      cstr(name).toLowerAscii.replace('_', ' ') == "transverse mercator"

proc negativeScale(c: CtxRef, crs: Crs): NegativeScale =
  # Whether the projection of crs, of its horizontal part, or of the projected
  # CRS it is derived from has a scale factor below 0, and what PROJ does with
  # it: it computes only a Transverse Mercator without a false easting or
  # northing. The conversion that derives a CRS is not asked: an affine one has
  # coefficients that may be negative.
  result = noNegativeScale
  let part = horizontal(c, crs)
  if not part.isNil:
    let kind = proj_get_type(part.pj)
    if kind == PJ_TYPE_DERIVED_PROJECTED_CRS:
      let base = proj_get_source_crs(c.handle, part.pj)
      if base != nil:
        result = negativeScale(c, toCrs(c, base))
    elif kind == PJ_TYPE_PROJECTED_CRS:
      let conversion = proj_crs_get_coordoperation(c.handle, part.pj)
      if conversion != nil:
        var negative, falseOrigin = false
        for i in 0.cint ..< proj_coordoperation_get_param_count(c.handle, conversion):
          var name: ptr ConstChar = nil
          var value: cdouble = 0
          if proj_coordoperation_get_param(
            c.handle,
            conversion,
            i,
            addr name,
            nil,
            nil,
            addr value,
            nil,
            nil,
            nil,
            nil,
            nil,
            nil,
          ) != 0:
            # "Scale factor at natural origin", "False easting", ...;
            # "Scale_Factor" in the WKT1 of a method PROJ does not know.
            let parameter = cstr(name).toLowerAscii
            if value < 0 and parameter.startsWith("scale"):
              negative = true
            elif value != 0 and parameter.startsWith("false"):
              falseOrigin = true
        if negative:
          if isTransverseMercator(c, conversion) and not falseOrigin:
            result = axesTurned
          else:
            result = notComputed
        proj_destroy(conversion)

proc checkAxes(c: CtxRef, crs: Crs, axes: seq[Axis]) =
  # Raises ProjAxisError unless axes are geocentric X, Y, Z, or east, north
  # (and up) with angles in degrees, and true of the coordinates.
  var geocentric = axes.len == 3
  for a in axes:
    if a.direction notin ["geocentricX", "geocentricY", "geocentricZ"]:
      geocentric = false
  var why = ""
  if geocentric:
    discard
  elif axes.len < 2 or axes[0].direction != "east" or axes[1].direction != "north":
    why = "its axes are not east, north"
  elif axes.len >= 3 and axes[2].direction != "up":
    why = "its third axis is not up"
  else:
    for a in axes:
      if a.angular and not a.isDegree:
        why = "its angles are in " & a.unitName & ", not degrees"
    case negativeScale(c, crs)
    of noNegativeScale:
      discard
    of axesTurned:
      raise (ref ProjAxisError)(
        msg:
          $crs & ": its scale factor is negative, so x runs west and y south " &
          "although its axes say east, north; pass allowOtherAxes = true to use it " &
          "so, or to use the EPSG CRS of the same system that getEpsgMatches " &
          "suggests, whose axes say west, south. For x east and y north in " &
          "Hartebeesthoek94, use its Inverted Lo17 to Lo33, among EPSG:11296 to " &
          "EPSG:11306"
      )
    of notComputed:
      raise (ref ProjAxisError)(msg: $crs & ": its scale factor is negative")
  if why.len > 0:
    var dirs = ""
    for a in axes:
      if dirs.len > 0:
        dirs.add ", "
      dirs.add a.direction & " (" & a.unitName & ")"
    raise (ref ProjAxisError)(
      msg:
        $crs & ": " & why & " (here: " & dirs &
        "); pass allowOtherAxes = true to use it so"
    )

proc completeSearch(
    c: CtxRef,
    st: ref TransformState,
    source, target: Crs,
    area: Option[LonLatBox],
    allowBallpark: bool,
) =
  # The full search: every operation with the grids PROJ knows counted as
  # present, in PROJ's ranking (what it chooses from with onlyBest), appended
  # after those already listed, so that their indices stay; then the
  # report. Leaves st as it was when it raises, so a later call tries again.
  when defined(nimProjStaticRunner):
    if failFullSearches > 0:
      dec failFullSearches
      raise failure(
        ProjOperationError,
        "cannot list the operations",
        c,
        proj_context_errno(c.handle),
      )
  var known: seq[Operation]
  var onlyConverts: seq[bool]
  var unsupportedMethod = st.unsupportedMethod
  let found = searchOperations(
    c, source, target, area, allowBallpark, PROJ_GRID_AVAILABILITY_KNOWN_AVAILABLE,
    known, onlyConverts, unsupportedMethod,
  )
  inc fullSearches
  var extra = 0
  for op in known:
    if not st.ops.hasName(op.name):
      inc extra
  if st.ops.len + extra > int(high(int16)):
    raise (ref ProjOperationError)(
      msg:
        "more than " & $high(int16) & " operations from " & $source & " to " & $target
    )
  for i, op in known.mpairs:
    if not st.ops.hasName(op.name):
      st.ops.add move(op)
      st.onlyConverts.add onlyConverts[i]
  st.better = betterIn(st.ops, if area.isSome: area.get else: world)
  st.knownFound = found
  st.unsupportedMethod = unsupportedMethod
  st.complete = true

proc unusableGrids(
    c: CtxRef,
    st: ref TransformState,
    source, target: Crs,
    area: Option[LonLatBox],
    allowBallpark: bool,
): string =
  # For the error of a transformer that cannot be made: the grid files its
  # operations lack, " (missing grid files: a, b; damaged grid files: /dir/c)",
  # "" when they lack none. Of the missing the first few, in the order of the
  # operations, "and N more"; the damaged all, as they lie in the user's
  # folders. Runs the full search if it has not run.
  const shown = 5
  if not st.complete:
    try:
      completeSearch(c, st, source, target, area, allowBallpark)
    except ProjOperationError:
      discard # the error this text is for says that there is no transformer
  c.clearLog()
  var missing, damaged: seq[string] = @[]
  for op in st.ops:
    for g in op.grids:
      if g.damaged:
        # Every copy: a good one in any folder would have been used.
        for path in c.damagedPaths(g.name.gridFile):
          if path notin damaged:
            damaged.add path
      elif not g.available and g.name notin missing:
        missing.add g.name
  result = ""
  if missing.len > 0:
    let more = missing.len - shown
    if more > 0:
      missing.setLen shown
    result.add "missing grid files: " & missing.join(", ")
    if more > 0:
      result.add " and " & $more & " more"
  if damaged.len > 0:
    if result.len > 0:
      result.add "; "
    result.add "damaged grid files: " & damaged.join(", ")
  if result.len > 0:
    result = " (" & result & ")"

# ------------------------------------------------------------ creating --

proc requirePipeline(st: ref TransformState, what: string) =
  if st.ops.len > 0 and st.ops.allIt(it.definition.len == 0):
    raise (ref ProjOperationError)(
      msg:
        what & ": PROJ cannot compute " & st.unsupportedMethod &
        ". No transformer option enables it"
    )

proc newTransformer*(
    source, target: Crs,
    area = none(LonLatBox),
    allowBallpark = true,
    onlyBest = false,
    allowOtherAxes = false,
    refuseOutsideArea = false,
): Transformer =
  ## A transformer from `source` to `target`, which must come from the same
  ## context.
  ##
  ## * `area` narrows the operations to those whose area of use meets it,
  ##   and is the place `betterAnywhere` judges. Points outside it are still
  ##   transformed, by what remains (see `Outcome`).
  ## * `allowBallpark = false` refuses ballpark operations, and refuses a
  ##   point for which PROJ would take its last resort, an operation used
  ##   outside its area of use (the transform raises, the array form gives
  ##   +Inf and counts it failed): no better than a ballpark. PROJ judges
  ##   areas only when it found more than one operation; a sole operation
  ##   is used everywhere and is not refused for that.
  ## * `refuseOutsideArea = true` refuses every point outside the stated
  ##   area of use of the operation used, a sole operation's too, or flagged
  ##   by `Outcome.outsideCrs` for the source or target CRS. Only
  ##   `refuseOutsideArea` enables refusal for a CRS's own area.
  ## * `onlyBest = true` refuses to fall back: a point for which the
  ##   best-ranked operation cannot run fails, and creating fails when there
  ##   is only one operation and it cannot run.
  ## * `allowOtherAxes = true` accepts a CRS whose normalized axes are not
  ##   east, north (and up), or whose angles are not in degrees, or whose
  ##   scale factor is negative; refused with `ProjAxisError` otherwise. With
  ##   a negative scale factor (ESRI:102470 to ESRI:102489) the axes state
  ##   east, north and mean west, south: x grows to the west, y to the south.
  ##   PROJ computes that only for a Transverse Mercator without a false
  ##   easting or northing: with any other it computes no point.
  ##
  ## Raises `ProjOperationError` when there is no operation, naming the grid
  ## files the operations lack (at most five missing ones, every damaged one),
  ## or when PROJ can write none of those it found as a pipeline, naming the
  ## method it cannot compute: no option helps, another CRS for the same
  ## place may (`findCrs`). Raises `ValueError` for an empty `Crs` or CRS of
  ## two contexts. The grids are looked up now: a grid directory added to the
  ## context later needs a new transformer.
  ##
  ## Making one costs PROJ's search of the operations it can run, twice
  ## (once for the list, once inside PROJ): 0.03 s for WGS 84 to UTM, 0.25 s
  ## for NAD27 to NAD83, 0.12 s for EPSG:4979 (WGS 84, 3D) to EPSG:9518
  ## (WGS 84 + EGM2008 height). The full search the report needs
  ## (`candidates`) runs the first time a report is asked for: 0.13 s more for
  ## NAD27 to NAD83, 3.6 s for EPSG:4979 to EPSG:9518 (release build, EPSG
  ## v13.108); with `onlyBest` it runs at once, PROJ choosing from it, and
  ## when creation fails it runs too, to name the grids.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = newTransformer(ctx.newCrs("EPSG:4326"), ctx.newCrs("EPSG:32614"))
    let p = t.transform(Coord(x: -99.0, y: 30.0)) # longitude, latitude
    doAssert abs(p.x - 500_000.0) < 1e-6 # on the central meridian
    doAssert t.isBestAnywhere
  if source.isNil or target.isNil:
    raise newException(ValueError, "newTransformer: an empty Crs")
  let c = source.ctxOf
  if target.ctxOf != c:
    raise newException(
      ValueError, "newTransformer: the two CRS come from different contexts"
    )
  c.clearLog()
  let what = "no operation from " & $source & " to " & $target
  # The operations run between the CRS with normalized axes, so their names
  # and accuracies are PROJ's own for those.
  let src = normalized(c, source, what)
  let dst = normalized(c, target, what)
  let srcAxes = src.axes
  let dstAxes = dst.axes
  if not allowOtherAxes:
    checkAxes(c, source, srcAxes)
    checkAxes(c, target, dstAxes)
  # Searched before the ref is made: a raise inside the object constructor
  # would leave the ref allocated and never freed (seen with ORC).
  # Discarding missing grids can bring in other routes, such as through WGS 84.
  var ops: seq[Operation]
  var onlyConverts: seq[bool]
  var unsupportedMethod: string
  var found = searchOperations(
    c, src, dst, area, allowBallpark,
    PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID, ops, onlyConverts,
    unsupportedMethod,
  )
  let st = (ref TransformState)(
    current: -1,
    lastIndex: -1,
    last: Outcome(operation: -1),
    ops: move(ops),
    onlyConverts: move(onlyConverts),
    unsupportedMethod: move(unsupportedMethod),
  )
  if st.ops.len > int(high(int16)):
    raise (ref ProjOperationError)(
      msg: what & ": more than " & $high(int16) & " operations"
    )
  if onlyBest:
    # PROJ then chooses from the full search: run it now.
    completeSearch(c, st, src, dst, area, allowBallpark)
    found = st.knownFound
  st.requirePipeline(what)
  # With one operation found, proj_create_crs_to_crs returns it as it is,
  # judging no area; with more, it chooses per point by their areas.
  let areaJudged = found > 1
  var pa: ptr PJ_AREA = nil
  if area.isSome:
    let a = area.get
    pa = proj_area_create()
    proj_area_set_bbox(pa, a.west, a.south, a.east, a.north)
  let opts = allocCStringArray(
    [
      if allowBallpark: "ALLOW_BALLPARK=YES" else: "ALLOW_BALLPARK=NO",
      if onlyBest: "ONLY_BEST=YES" else: "ONLY_BEST=NO",
    ]
  )
  let pj = proj_create_crs_to_crs_from_pj(c.handle, src.pj, dst.pj, pa, opts.toConst)
  deallocCStringArray(opts)
  if pa != nil:
    proj_area_destroy(pa)
  if pj == nil:
    let error = failure(ProjOperationError, what, c, proj_context_errno(c.handle))
    error.msg.add unusableGrids(c, st, src, dst, area, allowBallpark)
    st.requirePipeline(what)
    raise error
  # Before any transform PROJ names the operation it will use when it can
  # use only one; else "unavailable until proj_trans is called".
  var fixed = -1
  let first = cstr(proj_pj_info(pj).description)
  for i, op in st.ops:
    if op.name == first:
      fixed = i
  c.clearLog()
  let up = [srcAxes.hasUp, dstAxes.hasUp]
  let third = [srcAxes.len >= 3, dstAxes.len >= 3]
  let heightOrGeocentricZ = [
    srcAxes.anyIt(it.direction in ["up", "down", "geocentricZ"]),
    dstAxes.anyIt(it.direction in ["up", "down", "geocentricZ"]),
  ]
  result = Transformer(
    h: OpHandle(ctx: c, pj: pj),
    source: source,
    target: target,
    normal: [src, dst],
    axes: [srcAxes, dstAxes],
    degrees: [isLonLatDegrees(c, src, srcAxes), isLonLatDegrees(c, dst, dstAxes)],
    geocentric: [
      proj_get_type(src.pj) == PJ_TYPE_GEOCENTRIC_CRS,
      proj_get_type(dst.pj) == PJ_TYPE_GEOCENTRIC_CRS,
    ],
    area: area,
    allowBallpark: allowBallpark,
    refuseOutside: refuseOutsideArea,
    areaJudged: areaJudged,
    fixed: fixed,
    gridDirCount: c.gridDirs.len,
    st: st,
  )
  for side in 0 .. 1:
    let other = 1 - side
    result.heightMissing[side] = up[other] and not third[side]
    result.heightDropped[side] =
      heightOrGeocentricZ[side] and not heightOrGeocentricZ[other]

proc newTransformer*(
    ctx: ProjContext,
    source, target: string,
    area = none(LonLatBox),
    allowBallpark = true,
    onlyBest = false,
    allowOtherAxes = false,
    refuseOutsideArea = false,
): Transformer =
  ## A transformer between the CRS that `source` and `target` describe (see
  ## `newCrs`). Raises `ProjDefinitionError` for a definition `newCrs`
  ## refuses, else as the other `newTransformer`.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    doAssert abs(t.transform(Coord(x: 1.0, y: 0.0)).x - 111_319.49) < 0.01
  result = newTransformer(
    ctx.newCrs(source),
    ctx.newCrs(target),
    area,
    allowBallpark,
    onlyBest,
    allowOtherAxes,
    refuseOutsideArea,
  )

proc newTransformer*(
    ctx: ProjContext,
    source, target: Crs,
    area = none(LonLatBox),
    allowBallpark = true,
    onlyBest = false,
    allowOtherAxes = false,
    refuseOutsideArea = false,
): Transformer =
  ## The plain `newTransformer`, for two CRS of `ctx`.
  let c = ctx.state
  # An empty Crs has no context to compare: the plain form refuses it.
  if not source.isNil and not target.isNil and (source.ctxOf != c or target.ctxOf != c):
    raise newException(
      ValueError,
      "newTransformer: a CRS comes from another context than the one it is called on",
    )
  result = newTransformer(
    source, target, area, allowBallpark, onlyBest, allowOtherAxes, refuseOutsideArea
  )

# ------------------------------------------------------------ reporting --

template ctxChecked(t: Transformer): CtxRef =
  # Every public call starts here: a Defect for an empty transformer (kept
  # with -d:danger), ProjThreadError on another thread.
  let c = t.h.ctx
  if c == nil:
    emptyTransformer()
  c.checkThread()
  c

proc isNil*(t: Transformer): bool {.inline.} =
  ## True for a default or moved-from `Transformer`. Using one raises
  ## `AssertionDefect`. Checks the thread otherwise.
  if t.h.ctx != nil:
    t.h.ctx.checkThread()
  t.h.ctx == nil

proc source*(t: Transformer): Crs {.inline.} =
  ## The CRS coordinates are transformed from, as given.
  discard t.ctxChecked
  t.source

proc target*(t: Transformer): Crs {.inline.} =
  ## The CRS coordinates are transformed to, as given.
  discard t.ctxChecked
  t.target

proc sourceAxes*(t: Transformer): lent seq[Axis] {.inline.} =
  ## The axes of the source coordinates, in the order used here (x, y, z), as
  ## the CRS states them: one with a negative scale factor states east, north
  ## and means west, south (see `newTransformer`'s `allowOtherAxes`).
  discard t.ctxChecked
  t.axes[0]

proc targetAxes*(t: Transformer): lent seq[Axis] {.inline.} =
  ## The axes of the target coordinates, in the order used here (x, y, z), as
  ## the CRS states them: one with a negative scale factor states east, north
  ## and means west, south (see `newTransformer`'s `allowOtherAxes`).
  discard t.ctxChecked
  t.axes[1]

proc area*(t: Transformer): Option[LonLatBox] {.inline.} =
  ## The area of interest it was made with.
  discard t.ctxChecked
  t.area

proc heightUntransformed*(t: Transformer): bool {.inline.} =
  ## True when `transform` can report an untransformed height. From a 2D CRS
  ## into one with heights, any supplied z is counted. From a CRS with
  ## heights or geocentric XYZ into a CRS with neither, a supplied nonzero z
  ## is counted if the operation moves the point or is a ballpark. A conversion
  ## to WGS 84 / UTM carries GPS heights without a height warning.
  ## `inverse` applies these rules with source and target swapped. The
  ## per-point count is in `Outcome.heightUntransformed`. Use a destination
  ## with a height axis, such as `EPSG:2056+5728`, and check for its grid.
  discard t.ctxChecked
  t.heightMissing[0] or
    (t.heightDropped[0] and (t.fixed < 0 or not t.st.onlyConverts[t.fixed]))

proc complete(t: Transformer) =
  # Runs the full search the first time a report needs it, in the grid
  # directories of the moment the transformer was made: what PROJ chooses
  # from is from then. Checks the transformer and the thread every time.
  let c = t.ctxChecked
  if not t.st.complete:
    c.clearLog()
    c.withGridDirs(t.gridDirCount):
      completeSearch(c, t.st, t.normal[0], t.normal[1], t.area, t.allowBallpark)
    c.clearLog()

proc candidates*(t: Transformer): lent seq[Operation] =
  ## Every operation PROJ considered from `source` to `target` (within the
  ## area of interest, if one was given), including those it cannot run
  ## (`available == false`), for want of a grid or, with an empty
  ## `definition`, because it cannot compute their method:
  ##
  ## 1. first the operations PROJ chooses from when it transforms, as its
  ##    search without the operations needing a missing grid gives them;
  ##    found when the transformer is made;
  ## 2. then those of its search with every grid it knows of counted as
  ##    present, in its ranking, less those already listed: the full search,
  ##    run the first time a report needs it (this call, `betterForLast`,
  ##    `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`,
  ##    `missingGridsAnywhere`), or when the transformer is made with
  ##    `onlyBest` (PROJ then chooses from it). From EPSG:4979 (WGS 84, 3D)
  ##    to EPSG:9518 (WGS 84 + EGM2008 height) it takes 3.6 s (release build,
  ##    EPSG v13.108).
  ##
  ## Whenever the full search runs, it looks for grids in the directories the
  ## context had when the transformer was made, not in those added since
  ## (`addGridDirectory`).
  ##
  ## The full search only appends: an index in this list (`used`,
  ## `Outcome.operation`) means the same operation before and after it, and
  ## every operation a transform uses is in the first part. Raises
  ## `ProjOperationError` when the full search fails, and `ProjError` when the
  ## embedded database cannot be opened again (after `addGridDirectory`); the
  ## next call that needs the search tries again.
  ##
  ## For each point PROJ takes, among the operations it runs whose area of
  ## use (a bounding box, in the source CRS) holds the point, the one with
  ## the best stated accuracy, and between equals the one with the smallest
  ## area; if that one fails for the point it retries with the next (twice).
  ## A ballpark operation's area is the world: it is taken where nothing
  ## better holds the point. When no area holds it (no ballpark), PROJ uses
  ## the first operation that needs no grid, wherever that is meant for.
  ## `Outcome` reports which, per call or per point.
  t.complete()
  t.st.ops

proc betterAnywhere*(t: Transformer): lent seq[Operation] =
  ## The operations PROJ cannot run, because a grid file is missing or damaged (see
  ## their `grids`) or it cannot compute their method (an empty `definition`),
  ## that would be strictly more accurate somewhere in the transformer's
  ## `area` than every operation it can run there (or that
  ## would replace no operation at all there, a ballpark or one outside its
  ## area). Without an `area`, "somewhere" is anywhere in the world: a
  ## missing Alaska grid is listed for a transformer used in Texas. Use
  ## `betterForLast`, `betterIn` or `betterAt` for the place of the work. An empty
  ## `definition` means PROJ cannot compute the method; then no grid helps, also
  ## when one is listed; only another pair of systems does. Ballpark
  ## operations are never listed; equal stated accuracy is not better. Runs the full
  ## search if it has not run (see `candidates`).
  t.complete()
  t.st.better

proc isBestAnywhere*(t: Transformer): bool =
  ## True when `betterAnywhere` is empty: no operation skipped for a missing
  ## grid, or for a method PROJ cannot compute, would be more accurate anywhere
  ## in the transformer's `area` (the world when none was given).
  t.complete()
  t.st.better.len == 0

proc missingGrids*(ops: openArray[Operation]): seq[GridUse] =
  ## The grid files of `ops` that are missing, or there but `damaged`, each
  ## once, in that order. To use one, put it in a folder, add that folder with
  ## `addGridDirectory` and make a new transformer. A context remembers what it
  ## found: after a file was added to one of its folders, or a damaged one was
  ## replaced in place, make a new context, or add a folder to this one, before
  ## the new transformer. A grid of an operation with an empty `definition`
  ## does not help.
  for op in ops:
    for g in op.grids:
      if not g.available:
        var seen = false
        for r in result:
          if r.name == g.name:
            seen = true
        if not seen:
          result.add g

proc missingGridsAnywhere*(t: Transformer): seq[GridUse] =
  ## `missingGrids` of `betterAnywhere`.
  t.complete()
  missingGrids(t.st.better)

proc betterIn*(t: Transformer, place: LonLatBox): seq[Operation] =
  ## The operations PROJ cannot run, for a missing grid or a method it cannot
  ## compute, that would be strictly more accurate somewhere in `place` than
  ## every operation it can run there: `betterAnywhere` judged for `place`.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269") # NAD27 -> NAD83
    let texas = LonLatBox(west: -100, south: 29, east: -97, north: 32)
    doAssert t.betterIn(texas).missingGrids.len > 0 # no us_noaa_conus.tif
  t.complete()
  betterIn(t.st.ops, place)

# ------------------------------------------------------- longitude, latitude --

proc lonLatOp(c: CtxRef, crs: Crs): OpHandle =
  # crs -> longitude, latitude in degrees from Greenwich on its ellipsoid,
  # as PROJ itself judges areas of use (src/crs_to_crs.cpp).
  result = OpHandle(ctx: c, pj: nil)
  let geod = proj_crs_get_geodetic_crs(c.handle, crs.pj)
  if geod != nil:
    let datum = proj_crs_get_datum_forced(c.handle, geod)
    proj_destroy(geod)
    if datum != nil:
      let ellps = proj_get_ellipsoid(c.handle, datum)
      proj_destroy(datum)
      if ellps != nil:
        var a, b, rf: cdouble
        var computed: cint
        discard proj_ellipsoid_get_parameters(
          c.handle, ellps, addr a, addr b, addr computed, addr rf
        )
        let cs =
          proj_create_ellipsoidal_2D_cs(c.handle, PJ_ELLPS2D_LONGITUDE_LATITUDE, nil, 0)
        let geog = proj_create_geographic_crs(
          c.handle,
          "longitude, latitude",
          "unnamed datum",
          proj_get_name(ellps),
          a,
          rf,
          "Reference prime meridian",
          0,
          nil,
          0,
          cs,
        )
        proj_destroy(cs)
        proj_destroy(ellps)
        if geog != nil:
          let opts = allocCStringArray(["ALLOW_BALLPARK=YES", "ONLY_BEST=NO"])
          result.pj =
            proj_create_crs_to_crs_from_pj(c.handle, crs.pj, geog, nil, opts.toConst)
          deallocCStringArray(opts)
          proj_destroy(geog)
  c.clearLog()

proc lonLatOpOf(t: Transformer, side: int): ptr PJ =
  let st = t.st
  if not st.lonLatMade[side]:
    st.lonLat[side] = lonLatOp(t.h.ctx, t.normal[side])
    st.lonLatMade[side] = true
  st.lonLat[side].pj

proc lonLat(t: Transformer, side: int, c: PJ_COORD, lon, lat: var float): bool =
  # The point c of the source (side 0) or target (1) in longitude, latitude
  # degrees; false when it cannot be told.
  if t.degrees[side]:
    lon = normalLon(c.v[0])
    lat = c.v[1]
    result = true
  else:
    let pj = t.lonLatOpOf(side)
    result = false
    if pj != nil:
      let r = proj_trans(pj, PJ_FWD, c)
      if finite(r.v[0]) and finite(r.v[1]):
        lon = normalLon(r.v[0])
        lat = r.v[1]
        result = true

proc reproject(t: Transformer, side: int, w, s, e, n: float): array[4, float] =
  # The box w, s, e, n (degrees, not across the antimeridian) in the CRS of
  # side: the extent of 21 points along each edge, as PROJ's reproject_bbox.
  result = [-Inf, -Inf, Inf, Inf]
  if not (w == -180 and e == 180 and s == -90 and n == 90):
    let pj = t.lonLatOpOf(side)
    if pj != nil:
      result = [Inf, Inf, -Inf, -Inf]
      const steps = 20
      for j in 0 .. steps:
        let lon = w + float(j) * (e - w) / steps
        let lat = s + float(j) * (n - s) / steps
        for (x, y) in [(lon, s), (lon, n), (w, lat), (e, lat)]:
          var c: PJ_COORD
          c.v = [x, y, 0.0, NoEpoch]
          let r = proj_trans(pj, PJ_INV, c)
          if finite(r.v[0]) and finite(r.v[1]):
            result = [
              min(result[0], r.v[0]),
              min(result[1], r.v[1]),
              max(result[2], r.v[0]),
              max(result[3], r.v[1]),
            ]

proc boxOf(t: Transformer, a: LonLatBox, side: int, geographic: bool): CrsBox =
  # a in degrees (geographic) or in the CRS of side.
  result = CrsBox(made: true)
  if a != world:
    let (a1, a2) = parts(a)
    result.n = 1
    result.box[0] = [a1.west, a1.south, a1.east, a1.north]
    if a2.isSome:
      let p = a2.get
      result.box[1] = [p.west, p.south, p.east, p.north]
      result.n = 2
    if not geographic:
      for k in 0 ..< result.n:
        let r = result.box[k]
        result.box[k] = t.reproject(side, r[0], r[1], r[2], r[3])

proc makeBox(t: Transformer, i, side: int) {.noinline.} =
  let st = t.st
  if st.boxes[side].len < st.ops.len:
    st.boxes[side].setLen st.ops.len
  # PROJ compares a geocentric point's longitude, latitude; for a CRS in
  # longitude, latitude degrees its reprojection changes nothing.
  st.boxes[side][i] =
    t.boxOf(st.ops[i].areaOf, side, t.geocentric[side] or t.degrees[side])
  t.h.ctx.clearLog()

proc boxOf(t: Transformer, i, side: int): lent CrsBox {.inline.} =
  if i >= t.st.boxes[side].len or not t.st.boxes[side][i].made:
    t.makeBox(i, side)
  t.st.boxes[side][i]

const areaTolerance = 1e-9
  # degrees: a point on an area's edge can come back from a projection
  # outside it by rounding

proc makeCrsAreas(t: Transformer) {.noinline.} =
  # Not in newTransformer: with neither side in degrees the boxes take longer
  # to make than the transformer.
  let c = t.h.ctx
  let own = [horizontal(c, t.source), horizontal(c, t.target)]
  let normal = [horizontal(c, t.normal[0]), horizontal(c, t.normal[1])]
  var degrees = t.degrees
  for side in 0 .. 1:
    if not normal[side].isNil:
      if normal[side].pj != t.normal[side].pj:
        degrees[side] = isLonLatDegrees(c, normal[side], t.axes[side])
  var made = [CrsArea(kind: unchecked), CrsArea(kind: unchecked)]
  for side in 0 .. 1:
    if not own[side].isNil:
      let areas = statedAreas(c, own[side])
      if areas.len > 0:
        let axes = t.axes[side]
        if degrees[0] or degrees[1]:
          # Use a degree side for both CRS when only one is available.
          # With two, use each CRS's own longitude and latitude.
          made[side].kind =
            if degrees[0] and (side == 0 or not degrees[1]):
              sourceDegrees
            else:
              targetDegrees
        elif not normal[side].isNil:
          # With neither side in degrees, compare each projected side in
          # its own coordinates. Other axes can lack a usable 2D box.
          if proj_get_type(normal[side].pj) == PJ_TYPE_PROJECTED_CRS and axes.len >= 2 and
              axes[0].direction == "east" and axes[1].direction == "north":
            made[side].kind = projectedArea
        if made[side].kind != unchecked:
          made[side].stated = areas
          for a in areas:
            var b = t.boxOf(a, side, true)
            for k in 0 ..< b.n:
              b.box[k][0] -= areaTolerance
              b.box[k][1] -= areaTolerance
              b.box[k][2] += areaTolerance
              b.box[k][3] += areaTolerance
            made[side].geographic.add b
            if made[side].kind == projectedArea:
              made[side].projected.add t.boxOf(a, side, false)
  t.st.crsAreas = made
  inc crsAreasMade
  c.clearLog()

func contains(r: array[4, float], x, y: float): bool {.inline.} =
  x >= r[0] and x <= r[2] and y >= r[1] and y <= r[3]

func contains(b: CrsBox, x, y: float): bool {.inline.} =
  b.box[0].contains(x, y) or (b.n == 2 and b.box[1].contains(x, y))

func anyContains(areas: seq[CrsBox], x, y: float): bool {.inline.} =
  result = false
  for a in areas:
    if a.contains(x, y):
      return true

func coversWrapped(areas: seq[CrsBox], x, y: float): bool {.noinline.} =
  let lon = normalLon(x)
  (lon != x and areas.anyContains(lon, y)) or
    (180 - abs(lon) <= areaTolerance and areas.anyContains(-lon, y))

func coversDegrees(areas: seq[CrsBox], x, y: float): bool {.inline.} =
  areas.anyContains(x, y) or areas.coversWrapped(x, y)

proc outsideProjected(t: Transformer, side: int, point: PJ_COORD): bool {.noinline.} =
  template a(): untyped =
    t.st.crsAreas[side]

  if not a.projected.anyContains(point.v[0], point.v[1]):
    # A sampled projected box can miss an extremum. Confirm a miss in
    # degrees before reporting it. An unavailable inverse cannot prove it.
    var lon, lat: float
    if t.lonLat(side, point, lon, lat):
      result = not a.geographic.coversDegrees(lon, lat)

template outsideCrs(
    t: Transformer, side, inputSide: static int, input, output: PJ_COORD
): bool =
  case t.st.crsAreas[side].kind
  of unmade, unchecked:
    false
  of sourceDegrees, targetDegrees:
    if (t.st.crsAreas[side].kind == sourceDegrees) == (inputSide == 0):
      not t.st.crsAreas[side].geographic.coversDegrees(input.v[0], input.v[1])
    else:
      not t.st.crsAreas[side].geographic.coversDegrees(output.v[0], output.v[1])
  of projectedArea:
    t.outsideProjected(side, if side == inputSide: input else: output)

proc farOutside(
    t: Transformer, side, inputSide: int, input, output: PJ_COORD, o: var Outcome
): bool {.noinline.} =
  # For a point that `outsideCrs` found outside the CRS of side: whether it is
  # beyond the margin of every area. Records its distance in o.
  template a(): untyped =
    t.st.crsAreas[side]

  let pointSide =
    case a.kind
    of sourceDegrees: 0
    of targetDegrees: 1
    of unmade, unchecked, projectedArea: side
  let point = if pointSide == inputSide: input else: output
  var lon = point.v[0]
  var lat = point.v[1]
  if a.kind == projectedArea:
    discard t.lonLat(side, point, lon, lat) # it has one: `outsideProjected`
  result = true
  var nearest = Inf
  for area in a.stated:
    nearest = min(nearest, area.metresOutside(lon, lat))
    if not area.farOutside(lon, lat):
      result = false
  o.furthestOutsideCrs = max(o.furthestOutsideCrs, nearest)

proc inArea(t: Transformer, i, side: int, c: PJ_COORD): bool {.inline.} =
  # The point c, in the CRS of side, is within candidate i's area of use as
  # PROJ judges it to choose an operation (src/trans.cpp,
  # pj_get_suggested_operation).
  if t.boxOf(i, side).n == 0:
    result = true
  elif t.geocentric[side]:
    var lon, lat: float
    # (inside when it cannot be told)
    result = not t.lonLat(side, c, lon, lat) or t.boxOf(i, side).contains(lon, lat)
  else:
    result =
      t.boxOf(i, side).contains(c.v[0], c.v[1]) or
      (t.degrees[side] and t.boxOf(i, side).contains(normalLon(c.v[0]), c.v[1]))

proc place(t: Transformer, side: int, c: PJ_COORD, lon, lat: var float): bool =
  # `lonLat` of the point c, for a report about a place. False also when PROJ
  # was not asked (a side in degrees) and the numbers are no place: NaN,
  # infinity or a latitude beyond a pole, as in a result passed for its point.
  # 100 grads can come out a rounding above 90 degrees: that is the pole.
  result = false
  if t.lonLat(side, c, lon, lat):
    result = finite(lon) and abs(lat) <= 90 + areaTolerance # (NaN is not)

func noPlace(x, y: float, others = 0): ref ProjTransformError =
  # For the point (x, y), and as many others.
  var points = "(" & $x & ", " & $y & ")"
  if others > 0:
    points.add " and " & $others & " more, all the points given"
  (ref ProjTransformError)(
    msg:
      "no longitude and latitude for " & points &
      ": give points in the source CRS, as they are before the transform"
  )

proc betterAt*(t: Transformer, p: Coord): seq[Operation] =
  ## `betterIn` for the point `p`, given in the source CRS, as it is before
  ## `transform`. Raises `ProjTransformError` when `p` is no place there (no
  ## longitude and latitude, or a latitude beyond 90), as the result of the
  ## transform often is, and what `candidates` raises when the full search
  ## runs. With a projected source CRS, degrees passed by mistake are a place
  ## near its false origin, and are not noticed. Ask `isBestAnywhere` first: it
  ## needs no point. After a transform, `betterForLast` needs none either.
  var c: PJ_COORD
  c.v = [p.x, p.y, p.z, p.t]
  discard t.ctxChecked
  var lon, lat: float
  let placed = t.place(0, c, lon, lat)
  t.h.ctx.clearLog()
  if not placed:
    raise noPlace(p.x, p.y)
  t.complete()
  betterIn(t.st.ops, LonLatBox(west: lon, south: lat, east: lon, north: lat))

proc betterIn*(t: Transformer, x, y: openArray[float]): seq[Operation] =
  ## `betterIn` for the bounding box, in longitude and latitude, of the
  ## points (`x[i]`, `y[i]`) given in the source CRS (not across the
  ## antimeridian). Ask before `transform` changes the arrays in place, or
  ## `betterForLast` after it. Points that are no place there (see `betterAt`)
  ## are left out; empty arrays give an empty list.
  ##
  ## Raises `ProjTransformError` when points were given and none is a place, as
  ## with a geocentric source, where X and Y without Z are none: use `betterAt`,
  ## a box or `betterForLast`. Raises `ValueError` when `x` and `y` differ in
  ## length, and what `candidates` raises when the full search runs.
  if x.len != y.len:
    raise newException(
      ValueError, "coordinate arrays of different lengths: " & $x.len & ", " & $y.len
    )
  discard t.ctxChecked
  if t.geocentric[0] and x.len > 0:
    raise (ref ProjTransformError)(
      msg:
        "betterIn: X and Y without Z are no place in the geocentric source CRS: " &
        "use betterAt with X, Y and Z, betterIn with a box in degrees, or " &
        "betterForLast after the transform"
    )
  var box = LonLatBox(west: Inf, south: Inf, east: -Inf, north: -Inf)
  for i in 0 ..< x.len:
    var c: PJ_COORD
    c.v = [x[i], y[i], 0.0, NoEpoch]
    var lon, lat: float
    if t.place(0, c, lon, lat):
      box = LonLatBox(
        west: min(box.west, lon),
        south: min(box.south, lat),
        east: max(box.east, lon),
        north: max(box.north, lat),
      )
  t.h.ctx.clearLog()
  if box.west <= box.east:
    t.complete()
    result = betterIn(t.st.ops, box)
  elif x.len > 0:
    raise noPlace(x[0], y[0], x.len - 1)

# ------------------------------------------- the points of the last call --

proc coord(t: Transformer, side: int, p: array[3, float]): PJ_COORD =
  # The place p. A height moves no longitude and latitude: a NaN there does not
  # make p no place.
  result.v = [p[0], p[1], (if t.geocentric[side]: p[2] else: 0.0), NoEpoch]

proc remember(
    t: Transformer,
    side: int,
    x, y, z: float,
    transformed: bool,
    box: var InputBox,
    place: var array[3, float],
) {.noinline.} =
  # Adds a point to box as `addTransformed` does (y is within its maxY), but to
  # an empty one too, and one that PROJ did not transform when it is a place: a
  # point that failed or was refused for want of a grid is the one a reader asks
  # about, while NaN, infinity or a latitude of 200 is nowhere. PROJ is asked
  # only for a point outside box.
  let p = [x, y, (if t.geocentric[side]: z else: 0.0)]
  if not box.contains(p):
    var lon, lat: float
    if transformed or t.place(side, t.coord(side, p), lon, lat):
      if box.isEmpty:
        place = p
      box.add p

proc geocentricBox(t: Transformer, side: int, b: InputBox): LonLatBox =
  # Longitude is the direction of x, y: its extremes are at corners. Latitude
  # grows with z, and falls or grows with the distance from the axis: its
  # extremes are at the ends of both, but near the Earth's centre, where PROJ's
  # latitude jumps: the world then.
  const nearCentre = 1e6 # metres
  template nearest(i: int): float =
    clamp(0.0, b.low[i], b.high[i])

  template furthest(i: int): float =
    max(abs(b.low[i]), abs(b.high[i]))

  let near = hypot(nearest(0), nearest(1))
  let far = hypot(furthest(0), furthest(1))
  result = world
  if hypot(near, nearest(2)) > nearCentre:
    var lat = [Inf, -Inf]
    for distance in [near, far]:
      for z in [b.low[2], b.high[2]]:
        var unused, here: float
        # (PROJ has a latitude for every finite X, Y, Z)
        discard t.lonLat(side, t.coord(side, [distance, 0.0, z]), unused, here)
        lat = [min(lat[0], here), max(lat[1], here)]
    var lon = [-180.0, 180.0]
    if near > 0:
      let middle =
        radToDeg(arctan2((b.low[1] + b.high[1]) / 2, (b.low[0] + b.high[0]) / 2))
      lon = [middle, middle]
      for x in [b.low[0], b.high[0]]:
        for y in [b.low[1], b.high[1]]:
          let here = middle + normalLon(radToDeg(arctan2(y, x)) - middle)
          lon = [min(lon[0], here), max(lon[1], here)]
    result = wrapped(
      lon[0] - areaTolerance,
      max(lat[0] - areaTolerance, -90),
      lon[1] + areaTolerance,
      min(lat[1] + areaTolerance, 90),
    )

proc sampledBox(
    t: Transformer, side: int, b: InputBox, place: array[3, float]
): Option[LonLatBox] =
  # From points along the edges of b, in the CRS of side: longitude and latitude
  # have their extremes there, but for a pole within. Between two points a curve
  # leaves the line by an eighth of the second difference: a whole one is added
  # (beside a pole it is as large as the turn, so all longitudes come out).
  # A difference over `sharp` degrees says that the samples are too far apart to
  # tell what the edge does between them: the world.
  # The world when a point of an edge is off the map: PROJ has no longitude and
  # latitude for it, or one that lies elsewhere on the map (Hammer beyond its
  # ellipse). None when `place` has none either (PROJ turns numbers from one map
  # to another without asking where they are, when the maps differ in nothing but
  # the datum).
  const
    steps = 20
    sharp = 10.0
  let slack =
    1e-6 * (b.high[0] - b.low[0] + b.high[1] - b.low[1]) +
    1e-9 * (abs(b.low[0]) + abs(b.high[0]) + abs(b.low[1]) + abs(b.high[1]))
  let corners = [
    (b.low[0], b.low[1]),
    (b.high[0], b.low[1]),
    (b.high[0], b.high[1]),
    (b.low[0], b.high[1]),
    (b.low[0], b.low[1]),
  ]
  var placed, missed = false
  var west, east, lonBend, latBend = 0.0
  var south = Inf
  var north = -Inf
  var start, lon = 0.0 # of the first point; of this one, on from there
  for edge in 0 .. 3:
    let (x0, y0) = corners[edge]
    let (x1, y1) = corners[edge + 1]
    var before: array[2, array[2, float]] # the last two of this edge
    for i in 0 .. steps:
      let f = i / steps
      let c = t.coord(side, [x0 * (1 - f) + x1 * f, y0 * (1 - f) + y1 * f, 0.0])
      var here, lat: float
      var onMap = t.place(side, c, here, lat)
      if onMap:
        let back =
          proj_trans(t.lonLatOpOf(side), PJ_INV, t.coord(side, [here, lat, 0.0]))
        onMap = abs(back.v[0] - c.v[0]) + abs(back.v[1] - c.v[1]) <= slack
      if onMap:
        if not placed:
          placed = true
          start = here
        lon += normalLon(here - start - lon)
        west = min(west, lon)
        east = max(east, lon)
        south = min(south, lat)
        north = max(north, lat)
        if i >= 2:
          lonBend = max(lonBend, abs(lon - 2 * before[1][0] + before[0][0]))
          latBend = max(latBend, abs(lat - 2 * before[1][1] + before[0][1]))
        before = [before[1], [lon, lat]]
      else:
        missed = true
  if missed:
    var unused: float
    if placed or t.place(side, t.coord(side, place), unused, unused):
      result = some(world)
    else:
      result = none(LonLatBox)
  elif max(lonBend, latBend) > sharp:
    result = some(world)
  else:
    south -= latBend + areaTolerance
    north += latBend + areaTolerance
    west -= lonBend + areaTolerance
    east += lonBend + areaTolerance
    for pole in [-90.0, 90.0]:
      let r = proj_trans(t.lonLatOpOf(side), PJ_INV, t.coord(side, [0.0, pole, 0.0]))
      if b.low[0] <= r.v[0] and r.v[0] <= b.high[0] and b.low[1] <= r.v[1] and
          r.v[1] <= b.high[1]:
        south = min(south, pole)
        north = max(north, pole)
        west = -180
        east = 180
    result = some(wrapped(start + west, max(south, -90), start + east, min(north, 90)))

proc lastLonLatBox(t: Transformer): Option[LonLatBox] =
  # A box in longitude and latitude that holds every point of the last call that
  # is a place; none when none is, or when it cannot be told.
  let side = t.st.lastSide
  var b = t.st.lastBox
  if not t.geocentric[side]:
    b.low[2] = 0
    b.high[2] = 0
  result = none(LonLatBox)
  if not b.isEmpty:
    if b.low == b.high:
      var lon, lat: float
      if t.place(side, t.coord(side, b.low), lon, lat):
        result = some(LonLatBox(west: lon, south: lat, east: lon, north: lat))
    elif t.degrees[side]:
      result = some(wrapped(b.low[0], b.low[1], b.high[0], b.high[1]))
    elif t.geocentric[side]:
      result = some(t.geocentricBox(side, b))
    else:
      result = t.sampledBox(side, b, t.st.lastPlace)

proc betterForLast*(t: Transformer): seq[Operation] =
  ## `betterIn` for the input extent of the last point, array or rectangle
  ## transform in either direction. It finds operations a missing grid or
  ## a method PROJ cannot compute keeps out that
  ## would have been more accurate somewhere among them. It needs no point, so it
  ## can be asked after arrays
  ## were changed in place and after `inverse`, where `betterAt` cannot.
  ##
  ## The points count that are a place in the CRS they came in, also those that
  ## failed or were refused. NaN, infinity and a latitude beyond 90 are left
  ## out, and so is a geocentric X, Y from arrays without z.
  ##
  ## It judges one box in longitude and latitude that holds all of them, so
  ## points far apart can list operations for places between them. The list may
  ## hold more than the points need: it is built to lack none, for the place of
  ## each point in the CRS it came in. Where the box in the CRS of the points goes
  ## beyond the edge of the map, or the map bends too sharply along an edge of it,
  ## it judges the whole world: so it can for points right beside a pole, where
  ## the longitude turns too fast.
  ##
  ## Raises `ProjTransformError` when no point was transformed yet, when the last
  ## call had none, and when it cannot tell where any of them is, and what
  ## `candidates` raises when the full search runs.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:32039", "EPSG:2277") # Texas, NAD27 -> NAD83
    var xs = [2_100_000.0, 2_200_000.0]
    var ys = [500_000.0, 600_000.0]
    discard t.transform(xs, ys) # in place: xs and ys are no longer NAD27
    doAssert t.betterForLast.missingGrids.len > 0 # no us_noaa_conus.tif
  discard t.ctxChecked
  let points = t.st.last.points
  if points == 0:
    raise (ref ProjTransformError)(
      msg: "betterForLast: no call before it, or the last one had no points"
    )
  let box = t.lastLonLatBox
  t.h.ctx.clearLog()
  if box.isNone:
    # A refused rectangle has no point that is a place: none of the other causes apply.
    let cause =
      if t.st.refusedRectangle:
        "the last call refused its rectangle"
      else:
        "NaN, infinity, a latitude beyond 90, outside the map, " &
          "geocentric X and Y without Z, or numbers so large that the map does not " &
          "reach them"
    raise (ref ProjTransformError)(
      msg:
        "betterForLast: cannot tell where any of the points of the last call (" & $points &
        ") is: " & cause
    )
  t.complete()
  betterIn(t.st.ops, box.get)

# --------------------------------------------------------- transforming --

proc noteSwitch(t: Transformer) {.noinline.} =
  let c = t.h.ctx
  let st = t.st
  st.current = -2 # not among the candidates (never seen)
  for i, op in st.ops:
    if op.name == c.opName:
      st.current = i
      break

proc identify(t: Transformer): int {.inline.} =
  # The candidate PROJ used for the point it just transformed: the one it
  # last said it switched to (`track`), or the only one it has.
  result = t.fixed
  if result < 0:
    if t.h.ctx.opChanged:
      t.noteSwitch()
    result = t.st.current

proc onePoint(
    t: Transformer,
    dir: static PJ_DIRECTION,
    c: var PJ_COORD,
    countHeight, countNonzeroHeight: bool,
    o: var Outcome,
): int =
  # Transforms c in place and records it in o; returns the candidate used,
  # -1 when it failed or was refused, -2 for one not among the candidates.
  # Direction is fixed for the call, including which input and output to judge.
  let input = c
  inc o.points
  track(t.h.ctx):
    c = proj_trans(t.h.pj, dir, c)
  # Before anything else: PROJ may have switched operations for this point
  # even when it fails, and says so only once.
  let used = t.identify()
  if not (finite(c.v[0]) and finite(c.v[1]) and finite(c.v[2])):
    inc o.failed
    return -1
  const inputSide = ord(dir == PJ_INV)

  var ballpark, timeDependent: bool
  var accuracy: Option[float]
  if used >= 0:
    let op = addr t.st.ops[used]
    if not t.inArea(used, inputSide, input):
      inc o.outsideArea
      if t.refuseOutside or (not t.allowBallpark and t.areaJudged):
        c.v = [Inf, Inf, Inf, input.v[3]]
        inc o.failed
        return -1
    ballpark = op.ballpark
    timeDependent = op.timeDependent
    accuracy = op.accuracy
  if t.st.crsAreas[0].kind == unmade:
    t.makeCrsAreas()
  let outsideSource = t.outsideCrs(0, inputSide, input, c)
  let outsideTarget = t.outsideCrs(1, inputSide, input, c)
  if outsideSource or outsideTarget:
    inc o.outsideCrs
    let farFromSource = outsideSource and t.farOutside(0, inputSide, input, c, o)
    let farFromTarget = outsideTarget and t.farOutside(1, inputSide, input, c, o)
    if farFromSource or farFromTarget:
      inc o.farOutsideCrs
    if t.refuseOutside:
      t.st.refusedSource = outsideSource
      c.v = [Inf, Inf, Inf, input.v[3]]
      inc o.failed
      return -1
  if ballpark:
    inc o.ballpark
  if timeDependent and input.v[3] == NoEpoch:
    inc o.noEpoch
  if accuracy.isNone:
    inc o.unknownAccuracy
  elif o.worstAccuracy.isNone or accuracy.get > o.worstAccuracy.get:
    o.worstAccuracy = accuracy
  result = used
  if countHeight or (
    countNonzeroHeight and input.v[2] != 0.0 and
    (used < 0 or not t.st.onlyConverts[used])
  ):
    inc o.heightUntransformed
  if result != o.operation and not o.mixed:
    if o.operation == -1 and o.points - o.failed == 1:
      o.operation = result
    else:
      o.mixed = true
      o.operation = -1

proc crsAreaRefusal(t: Transformer): string =
  let crs = if t.st.refusedSource: t.source else: t.target
  let id = crs.id
  let name = crs.name & (if id.len == 0: "" else: " (" & id & ")")
  result = "outside the area of use of " & name & " (refused: refuseOutsideArea)"

proc transformPoint(t: Transformer, p: Coord, dir: static PJ_DIRECTION): Coord =
  let ctx = t.ctxChecked
  ctx.clearLog()
  var c: PJ_COORD
  c.v = [p.x, p.y, p.z, p.t]
  var o = Outcome(operation: -1)
  const side = ord(dir == PJ_INV)
  let used = t.onePoint(dir, c, t.heightMissing[side], t.heightDropped[side], o)
  t.st.last = o
  t.st.lastIndex = used
  t.st.lastSide = side
  t.st.lastBox = InputBox(low: [p.x, p.y, p.z], high: [p.x, p.y, p.z])
  t.st.refusedRectangle = false
  if o.failed > 0:
    let what =
      "cannot transform (" & $p.x & ", " & $p.y & ", " & $p.z & ")" &
      (if dir == PJ_INV: " backwards" else: "")
    if o.outsideCrs > 0:
      ctx.clearLog()
      raise (ref ProjTransformError)(msg: what & ": " & t.crsAreaRefusal())
    if not (finite(p.x) and finite(p.y) and finite(p.z)) or p.t.isNaN:
      ctx.clearLog()
      raise (ref ProjTransformError)(msg: what & ": not a finite number")
    if o.outsideArea > 0:
      ctx.clearLog()
      raise (ref ProjTransformError)(
        msg:
          what & ": outside the area of use " &
          "of the operation PROJ would use (refused: " &
          (if t.refuseOutside: "refuseOutsideArea" else: "allowBallpark = false") & ")"
      )
    let error = failure(ProjTransformError, what, ctx, proj_errno(t.h.pj))
    # onePoint returns -1 on failure. With onlyBest, even a fixed candidate
    # may not have run when PROJ found no matching operation.
    let index = t.identify()
    if index >= 0 and error.code != PROJ_ERR_COORD_TRANSFM_NO_OPERATION:
      # Only files that are there: one refused when opened is no part of it.
      let grids = t.st.ops[index].grids.filterIt(it.available).mapIt(it.name)
      if grids.len > 0:
        error.msg.add " (grid files: " & grids.join(", ") & ")"
        if error.code in [0, PROJ_ERR_OTHER_NO_INVERSE_OP]:
          error.msg.add ". A damaged file can cause this error."
    raise error
  ctx.clearLog()
  result = Coord(x: c.v[0], y: c.v[1], z: c.v[2], t: c.v[3])

proc transform*(t: Transformer, p: Coord): Coord =
  ## `p` in the target CRS. Raises `ProjTransformError` when PROJ cannot
  ## transform it (outside the projection's or every operation's domain, a
  ## NaN or infinite coordinate in) or when `allowBallpark = false`,
  ## `refuseOutsideArea = true` or `onlyBest = true` refuses the point.
  ## When PROJ fails on an operation that uses grids, the error names the grid files it found.
  ## `lastOutcome` tells how it was transformed.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let p = t.transform(Coord(x: -99.0, y: 0.0))
    doAssert abs(p.x - 500_000.0) < 1e-6 and abs(p.y) < 1e-6
    doAssert t.lastOutcome.failed == 0 and t.lastOutcome.ballpark == 0
  transformPoint(t, p, PJ_FWD)

proc inverse*(t: Transformer, p: Coord): Coord =
  ## `p`, given in the target CRS, back in the source CRS. Raises
  ## `ProjTransformError` as `transform` does.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let p = t.inverse(Coord(x: 500_000.0, y: 0.0))
    doAssert abs(p.x + 99.0) < 1e-9 and abs(p.y) < 1e-9
  transformPoint(t, p, PJ_INV)

iterator boundsSamples(
    b: Bounds, n: int, dx, dy: float, interior: bool
): tuple[x, y: float] =
  # PROJ 9.9.1 walks a ring, then samples a grid unless the output crosses
  # the antimeridian. This order also determines the last reported operation.
  for i in 0 ..< n:
    yield (b.minX, b.maxY - float(i) * dy)
  for i in 0 ..< n:
    yield (b.minX + float(i) * dx, b.minY)
  for i in 0 ..< n:
    yield (b.maxX, b.minY + float(i) * dy)
  for i in 0 ..< n:
    yield (b.maxX - float(i) * dx, b.maxY)
  if interior:
    for j in 1 ..< n - 1:
      for i in 0 ..< n:
        yield (b.minX + float(i) * dx, b.minY + float(j) * dy)

proc rejectBounds(t: Transformer, side: int, msg: string) {.noreturn.} =
  t.st.last = Outcome(points: 1, failed: 1, operation: -1)
  t.st.lastIndex = -1
  t.st.lastSide = side
  t.st.lastBox = InputBox()
  t.st.lastPlace = default(array[3, float])
  t.st.refusedRectangle = true
  t.h.ctx.clearLog()
  raise (ref ProjTransformError)(msg: msg)

proc boundsInDirection(
    t: Transformer, b: Bounds, densify: int, dir: static PJ_DIRECTION
): Bounds =
  let ctx = t.ctxChecked
  const side = ord(dir == PJ_INV)
  const reverseDir = (if dir == PJ_FWD: PJ_INV else: PJ_FWD)
  let what =
    if dir == PJ_FWD: "cannot transform bounds" else: "cannot transform bounds backwards"
  if not (finite(b.minX) and finite(b.minY) and finite(b.maxX) and finite(b.maxY)):
    t.rejectBounds(side, what & ": an edge is not a finite number")
  if b.minY > b.maxY:
    raise newException(ValueError, "bounds: minY exceeds maxY")
  if densify notin 0 .. 10000:
    raise newException(ValueError, "bounds: densify must be between 0 and 10000")
  let crosses = b.minX > b.maxX
  let pj = t.h.pj
  if crosses:
    let axes = t.axes[side]
    if axes.len == 0 or
        not (axes[0].direction == "east" and axes[0].angular and axes[0].isDegree):
      raise newException(
        ValueError, "bounds: minX exceeds maxX on an axis other than longitude degrees"
      )

  let n = densify + 1
  let dx = (b.maxX - b.minX + (if crosses: 360.0 else: 0.0)) / float(n)
  let dy = (b.maxY - b.minY) / float(n)
  var operationId = cstr(proj_pj_info(pj).id)
  if t.areaJudged and operationId in ["", "noop"]:
    # PROJ uses the last-selected operation's ID to shortcut a no-op or refuse
    # an unavailable operation. Try a candidate on the same handle so its
    # options, grids and geographic axes still apply.
    for (x, y) in boundsSamples(b, n, dx, dy, true):
      var p: PJ_COORD
      p.v = [x, y, 0.0, NoEpoch]
      track(ctx):
        discard proj_trans(pj, dir, p)
      discard t.identify()
      if ctx.opChanged:
        operationId = cstr(proj_pj_info(pj).id)
        if operationId notin ["", "noop"]:
          break
  let noop = operationId == "noop"
  if crosses and not noop and proj_degree_input(pj, dir) == 0:
    t.rejectBounds(
      side,
      what & ": PROJ cannot sample this wrapped input. " &
        "Split it at 180 degrees and call once for each side.",
    )

  ctx.clearLog()
  var status: cint
  track(ctx):
    status = proj_trans_bounds(
      ctx.handle,
      pj,
      dir,
      b.minX,
      b.minY,
      b.maxX,
      b.maxY,
      addr result.minX,
      addr result.minY,
      addr result.maxX,
      addr result.maxY,
      cint(densify),
    )
  discard t.identify() # The native call can change the current operation before replay.
  let nativeError =
    if status == 0:
      failure(ProjTransformError, what, ctx, proj_errno(pj))
    else:
      nil

  var o = Outcome(operation: -1)
  var last = -1
  var box = InputBox()
  var place: array[3, float]
  var error: ref ProjTransformError = nil
  template sample(sampleDir: static PJ_DIRECTION, x, y: float, pole = false) =
    let sx = x
    let sy = y
    var c: PJ_COORD
    c.v = [sx, sy, 0.0, NoEpoch]
    let outsideCrs = o.outsideCrs
    let outsideArea = o.outsideArea
    ctx.clearLog()
    last = t.onePoint(sampleDir, c, false, false, o)
    if error == nil:
      if last == -1:
        # A crossing box can sample beyond either end of the longitude range.
        let shownX =
          if crosses and sx > 180:
            sx - 360
          elif crosses and sx < -180:
            sx + 360
          else:
            sx
        let where =
          if pole:
            "the pole (longitude " & $shownX & ", latitude " & $sy & ")"
          else:
            "(" & $shownX & ", " & $sy & ")"
        let sampleWhat = what & " at " & where
        if o.outsideCrs > outsideCrs:
          error = (ref ProjTransformError)(msg: sampleWhat & ": " & t.crsAreaRefusal())
        elif o.outsideArea > outsideArea:
          let option =
            if t.refuseOutside: "refuseOutsideArea" else: "allowBallpark = false"
          error = (ref ProjTransformError)(
            msg:
              sampleWhat & ": outside the area of use of the operation PROJ would use " &
              "(refused: " & option & ")"
          )
        else:
          error = failure(ProjTransformError, sampleWhat, ctx, proj_errno(pj))

  # Replay the contributing pole probe, if any. Probes outside the input only
  # test containment and their failures say nothing about this rectangle.
  let nativeSampled = status != 0 and not noop
  let degreeOutput = nativeSampled and proj_degree_output(pj, dir) != 0
  if degreeOutput:
    for latitude in [90.0, -90.0]:
      var pole: PJ_COORD
      pole.v = [0.0, latitude, 0.0, NoEpoch]
      track(ctx):
        pole = proj_trans(pj, reverseDir, pole)
      discard t.identify()
      if b.minX < pole.v[0] and pole.v[0] < b.maxX and b.minY < pole.v[1] and
          pole.v[1] < b.maxY:
        sample(reverseDir, 0.0, latitude, pole = true)
        break

  let maxY =
    if t.degrees[side]:
      90 + areaTolerance
    else:
      Inf
  for (x, y) in boundsSamples(
    b, n, dx, dy, nativeSampled and result.minX <= result.maxX
  ):
    sample(dir, x, y)
    if not t.geocentric[side] and abs(y) <= maxY:
      let westToEast =
        if crosses and x < b.minX:
          x + 360.0
        else:
          x
      t.remember(side, westToEast, y, 0.0, last != -1, box, place)

  # PROJ refused the rectangle after every sample passed: one more failure, so the
  # outcome is never clean.
  let longitudeOut =
    degreeOutput and
    (result.minX < -180 - areaTolerance or result.maxX > 180 + areaTolerance)
  if error == nil and (nativeError != nil or longitudeOut):
    inc o.points
    inc o.failed
  t.st.last = o
  t.st.lastIndex = last
  t.st.lastSide = side
  t.st.lastBox = box
  t.st.lastPlace = place
  t.st.refusedRectangle = false
  ctx.clearLog()
  if error != nil:
    error.msg.add " (" & $o.failed & " of " & $o.points &
      " samples failed or were refused)"
    raise error
  if nativeError != nil:
    raise nativeError
  if longitudeOut:
    # A no-op candidate can leave the native grid's unrolled longitudes in the result.
    raise (ref ProjTransformError)(
      msg: what & ": PROJ returned a longitude outside -180 to 180"
    )

proc transformBounds*(t: Transformer, b: Bounds, densify = 21): Bounds =
  ## Estimates the extent in the target CRS from PROJ's sampled edges and
  ## interior. `densify` adds points per edge (0 to 10000). PROJ generally
  ## needs at least 2 when the output is in longitude and latitude degrees.
  ##
  ## For longitude degrees, give a crossing box with `minX > maxX`.
  ## Split a crossing result into `[minX, 180]` and `[-180, maxX]`
  ## with the same `minY` and `maxY` in each. If PROJ cannot sample a crossing
  ## input, split the input at 180 degrees and call once for each side.
  ##
  ## Raises `ValueError` for reversed limits other than a longitude crossing
  ## or a `densify` outside 0 to 10000. A `ValueError` leaves the previous
  ## `lastOutcome` in place. Raises `ProjTransformError` for a non-finite edge,
  ## a sample that fails or is refused, or a rectangle PROJ cannot bound.
  ## A non-finite edge or a refused wrapped input records one failure in
  ## `lastOutcome`, and a rectangle PROJ refuses after every sample passed adds
  ## one point and one failure, so the outcome is never clean. For a sample
  ## failure, the error gives the first failing sample's x and y, how many
  ## samples failed or were refused out of the total, and the CRS when the
  ## sample was refused for its area of use.
  ##
  ## Sampling uses z = 0 and no epoch. `lastOutcome` reports the audited
  ## samples. Extrema between samples can fall beyond the returned bounds.
  boundsInDirection(t, b, densify, PJ_FWD)

proc inverseBounds*(t: Transformer, b: Bounds, densify = 21): Bounds =
  ## Estimates the extent in the source CRS, given a rectangle in the target
  ## CRS. See `transformBounds` for sampling, antimeridian splitting,
  ## `lastOutcome` and errors.
  boundsInDirection(t, b, densify, PJ_INV)

proc lastOutcome*(t: Transformer): Outcome {.inline.} =
  ## The `Outcome` of the last point, array or rectangle transform in either
  ## direction. Before the first, all counts are zero and `operation == -1`.
  discard t.ctxChecked
  t.st.last

proc lastUsedOperation*(t: Transformer): Option[Operation] =
  ## The operation used for the last point of the last transform, with its
  ## accuracy. Returns none before the first transform or if that point
  ## failed or was refused. A rectangle PROJ refuses after sampling still returns
  ## the operation of its last sample. Points far apart may use different
  ## operations: see `Outcome`, or the array forms with `used`.
  discard t.ctxChecked
  let i = t.st.lastIndex
  if i >= 0:
    some(t.st.ops[i])
  else:
    none(Operation)

proc transformArrays(
    t: Transformer,
    dir: static PJ_DIRECTION,
    x, y: var openArray[float],
    z: ptr UncheckedArray[float],
    nz: int,
    times: ptr UncheckedArray[float],
    nt: int,
    epoch: float,
    used: ptr UncheckedArray[int16],
    nu: int,
): Outcome =
  # nz, nt, nu: -1 when not given.
  if x.len != y.len or (nz >= 0 and nz != x.len) or (nt >= 0 and nt != x.len) or
      (nu >= 0 and nu != x.len):
    var lens = $x.len & ", " & $y.len
    for n in [nz, nt, nu]:
      if n >= 0:
        lens.add ", " & $n
    raise newException(ValueError, "coordinate arrays of different lengths: " & lens)
  let ctx = t.ctxChecked
  ctx.clearLog()
  result = Outcome(operation: -1)
  var last = -1
  const side = ord(dir == PJ_INV)
  let countHeight = nz >= 0 and t.heightMissing[side]
  let countNonzeroHeight = t.heightDropped[side]
  let maxY =
    if t.degrees[side]:
      90 + areaTolerance
    else:
      Inf
  let geocentric = t.geocentric[side]
  var box = InputBox()
  var place = [0.0, 0.0, 0.0]
  var known = high(int) # `last` from here on is added at once: none yet
  for i in 0 ..< x.len:
    var c: PJ_COORD
    c.v = [x[i], y[i], (if nz >= 0: z[i] else: 0.0), (if nt >= 0: times[i]
      else: epoch)]
    last = t.onePoint(dir, c, countHeight, countNonzeroHeight, result)
    if last >= known:
      box.addTransformed(x[i], y[i], z[i], maxY, geocentric)
    elif abs(y[i]) <= maxY and (nz >= 0 or not geocentric):
      # A latitude beyond 90, a NaN, and X, Y without Z are no place.
      t.remember(side, x[i], y[i], (if nz >= 0: z[i] else: 0.0), last != -1, box, place)
      if not box.isEmpty:
        known = 0
    x[i] = c.v[0]
    y[i] = c.v[1]
    if nz >= 0:
      z[i] = c.v[2]
    if nu >= 0:
      used[i] = int16(last)
  ctx.clearLog() # each failed point is logged; the outcome counts them
  t.st.last = result
  t.st.lastIndex = last
  t.st.lastSide = side
  t.st.lastBox = box
  t.st.lastPlace = place
  t.st.refusedRectangle = false

template zPtr(z: openArray[float]): ptr UncheckedArray[float] =
  (if z.len > 0: cast[ptr UncheckedArray[float]](addr z[0]) else: nil)

template usedPtr(u: openArray[int16]): ptr UncheckedArray[int16] =
  (if u.len > 0: cast[ptr UncheckedArray[int16]](addr u[0]) else: nil)

proc transform*(t: Transformer, x, y: var openArray[float], epoch = NoEpoch): Outcome =
  ## Transforms the points (`x[i]`, `y[i]`) in place, with z = 0 and the
  ## epoch `epoch` for all. A point that fails comes out as +Inf (PROJ's
  ## HUGE_VAL) in x and y, or NaN for a NaN in. The first point judged
  ## allocates the transformer's area caches. There is no allocation per point.
  ## Raises `ValueError` when the arrays differ in length.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var xs = [-99.0, -99.0, 0.0]
    var ys = [0.0, 10.0, 200.0] # latitude 200 cannot be transformed
    let o = t.transform(xs, ys)
    doAssert o.points == 3 and o.failed == 1
    doAssert abs(xs[0] - 500_000.0) < 1e-6
    doAssert xs[2] == Inf
  transformArrays(t, PJ_FWD, x, y, nil, -1, nil, -1, epoch, nil, -1)

proc transform*(
    t: Transformer, x, y, z: var openArray[float], epoch = NoEpoch
): Outcome =
  ## As the two-array `transform`, with heights `z` transformed too (a point
  ## that fails comes out as +Inf in z as well).
  transformArrays(t, PJ_FWD, x, y, z.zPtr, z.len, nil, -1, epoch, nil, -1)

proc transform*(
    t: Transformer, x, y, z: var openArray[float], epochs: openArray[float]
): Outcome =
  ## As the three-array `transform`, with an epoch per point (`NoEpoch` for
  ## none).
  transformArrays(
    t, PJ_FWD, x, y, z.zPtr, z.len, epochs.zPtr, epochs.len, NoEpoch, nil, -1
  )

proc transform*(
    t: Transformer,
    x, y: var openArray[float],
    used: var openArray[int16],
    epoch = NoEpoch,
): Outcome =
  ## As the two-array `transform`, and sets `used[i]` to the index in
  ## `candidates` of the operation used for point i, -1 when it failed or
  ## was refused, or -2 when PROJ used an operation that is not among the
  ## candidates (not seen; counted in `unknownAccuracy`).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269") # NAD27 -> NAD83
    var xs = [-99.0, 10.0] # Texas, and Europe
    var ys = [30.0, 50.0]
    var used: array[2, int16]
    let o = t.transform(xs, ys, used)
    doAssert o.failed == 0 and o.ballpark == 1 and o.mixed
    doAssert t.candidates[used[1]].ballpark
  transformArrays(t, PJ_FWD, x, y, nil, -1, nil, -1, epoch, used.usedPtr, used.len)

proc transform*(
    t: Transformer,
    x, y, z: var openArray[float],
    used: var openArray[int16],
    epoch = NoEpoch,
): Outcome =
  ## As the three-array `transform`, with `used` as in the two-array one.
  transformArrays(
    t, PJ_FWD, x, y, z.zPtr, z.len, nil, -1, epoch, used.usedPtr, used.len
  )

proc transform*(
    t: Transformer,
    x, y, z: var openArray[float],
    epochs: openArray[float],
    used: var openArray[int16],
): Outcome =
  ## As the three-array `transform` with an epoch per point, with `used` as
  ## in the two-array one.
  transformArrays(
    t, PJ_FWD, x, y, z.zPtr, z.len, epochs.zPtr, epochs.len, NoEpoch, used.usedPtr,
    used.len,
  )

proc inverse*(t: Transformer, x, y: var openArray[float], epoch = NoEpoch): Outcome =
  ## As the two-array `transform`, from the target CRS back to the source.
  transformArrays(t, PJ_INV, x, y, nil, -1, nil, -1, epoch, nil, -1)

proc inverse*(t: Transformer, x, y, z: var openArray[float], epoch = NoEpoch): Outcome =
  ## As the three-array `transform`, from the target CRS back to the source.
  transformArrays(t, PJ_INV, x, y, z.zPtr, z.len, nil, -1, epoch, nil, -1)

proc inverse*(
    t: Transformer, x, y, z: var openArray[float], epochs: openArray[float]
): Outcome =
  ## As `transform` with an epoch per point, from the target CRS back.
  transformArrays(
    t, PJ_INV, x, y, z.zPtr, z.len, epochs.zPtr, epochs.len, NoEpoch, nil, -1
  )

proc inverse*(
    t: Transformer,
    x, y: var openArray[float],
    used: var openArray[int16],
    epoch = NoEpoch,
): Outcome =
  ## As `transform` with `used`, from the target CRS back to the source.
  transformArrays(t, PJ_INV, x, y, nil, -1, nil, -1, epoch, used.usedPtr, used.len)

proc inverse*(
    t: Transformer,
    x, y, z: var openArray[float],
    used: var openArray[int16],
    epoch = NoEpoch,
): Outcome =
  ## As `transform` with heights and `used`, from the target CRS back.
  transformArrays(
    t, PJ_INV, x, y, z.zPtr, z.len, nil, -1, epoch, used.usedPtr, used.len
  )

proc inverse*(
    t: Transformer,
    x, y, z: var openArray[float],
    epochs: openArray[float],
    used: var openArray[int16],
): Outcome =
  ## As `transform` with an epoch per point and `used`, from the target CRS
  ## back to the source.
  transformArrays(
    t, PJ_INV, x, y, z.zPtr, z.len, epochs.zPtr, epochs.len, NoEpoch, used.usedPtr,
    used.len,
  )

func isClean*(o: Outcome): bool =
  ## No point failed, and none went through a ballpark operation, an
  ## operation outside its area of use, a time-dependent one without an
  ## epoch, or one of unknown accuracy. No point had an untransformed height
  ## or was far outside the source's or the target's own area
  ## (`farOutsideCrs`). A point a little outside is clean: `outsideCrs`
  ## counts it, `furthestOutsideCrs` tells how far.
  o.failed == 0 and o.ballpark == 0 and o.outsideArea == 0 and o.farOutsideCrs == 0 and
    o.noEpoch == 0 and o.heightUntransformed == 0 and o.unknownAccuracy == 0
