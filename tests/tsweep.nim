# Every point's operation, as reported, is the one PROJ itself says it used
# (proj_trans_get_last_used_operation on an identical transformation), over
# random points mixed with points that fail, in both directions, with and
# without ballparks. PROJ fails at NAD27 to NAD83 points without ballparks (with
# and without grids) and at Texas points with grids (with and without
# ballparks). It fails at no Texas point without grids, at no NAD27 point with
# ballparks, and at no EPSG:9518 point (its one operation is a ballpark one), so
# those groups are counted but not floored. Forward points are taken in the
# source's coordinates of a case's place, inverse points in the target's.
#
# The accuracy a call reports (its worst, and how many points went by an
# operation that states none) is compared with that of the operations PROJ says
# it used, not of those it suggests: it goes on to another when one fails.
#
# Every refusal with a finite PROJ result must get -1 from PROJ's operation
# suggestion. A fresh transformation costs a search, so replay up to `replays`
# refusals per grid setting, case and direction, evenly spaced, to check that
# PROJ still gives a finite result without state from earlier points.
#
# Without ballparks, where the list holds more than one operation, an accepted
# point must not get -1: a point outside every area must be refused. Longitudes
# near -184 (176 E, Aleutians) must be wrapped to lie in an area.
# Count both checks for each grid setting and direction.
#
# Seen failing with the inverse input judged against the source side's area in
# `onePoint`, with `normalLon` dropped from `inArea`, with every 17th point
# inside an area refused (forward and inverse separately), refusals disabled only
# with grids, and an empty or nil factory list. Also tested a nil fresh
# transformation, Texas refusals disabled without grids, and Texas refusals
# injected with grids.
# Also seen failing with the source's box for Texas's inverse points (too few
# accepted), with every inverse operation reported as the next one in the list,
# with the northern bound of an area ignored, with each of the four bounds
# ignored for the projected systems alone (forward and inverse mismatches each
# time), with the inverse accuracy 5 m too high, with the inverse points of
# unknown accuracy not counted, and with the failed points of any one case and
# direction not counted.
# Also seen failing with grid-enabled strict inverse longitudes near -184
# shifted by 360, and with the suggestion cutoff raised to 10_000 or removed.
# Also seen failing with every projected box's eastern bound 30e6 too far out
# (104 mismatches), and with the stated accuracy of every operation below 1 m
# raised by 0.5 m (2005 points; without the per-point accuracy check only the
# four calls whose worst is below 1 m fail).

import std/[math, options, random, unittest]
import nimProjStatic
import nimProjStatic/private/[abi, core]
import fixtures

type
  Box = tuple[x0, x1, y0, y1: float]
  Case =
    tuple
      source, target: string
      boxes: array[2, Box] # forward points (source), inverse points (target)
      geographic: bool
      top: float # one point in eight lies from the box's north up to here; 0: none
      ballparkOnly: bool # no transformer without ballparks

const
  # NAD27, NAD83 and WGS 84 longitudes and latitudes of a place differ by far
  # less than these boxes' size, so one box serves both directions.
  Conus: Box = (-170.0, 20.0, 10.0, 75.0)
  Globe: Box = (-180.0, 180.0, -80.0, 80.0)
  # Texas Central in US feet: NAD27 (EPSG:32039) and NAD83 (EPSG:2277) have the
  # same projection origin, but false easting and northing of 2_000_000 and 0
  # against 2_296_583.333 and 9_842_500 (the EPSG registry's parameters). The
  # box goes past the operations' areas on every side, so that points lie
  # beyond those bounds: the outermost eastern bound is 13e6 in NAD27, and the
  # box reaches 16e6.
  Texas27: Box = (-9e6, 16e6, -6e6, 12e6)
  Texas83: Box = (
    Texas27.x0 + 296_583.333,
    Texas27.x1 + 296_583.333,
    Texas27.y0 + 9_842_500.0,
    Texas27.y1 + 9_842_500.0,
  )
  cases: array[3, Case] = [
    # Up to 89 N: north of every NAD27 to NAD83 operation's area.
    ("EPSG:4267", "EPSG:4269", [Conus, Conus], true, 89.0, false),
    ("EPSG:32039", "EPSG:2277", [Texas27, Texas83], false, 0.0, false),
    ("EPSG:4979", "EPSG:9518", [Globe, Globe], true, 0.0, true),
  ]
  perRun = 1000
  replays = 20

proc proj_get_suggested_operation(
  ctx: ptr PJ_CONTEXT,
  operations: ptr PJ_OBJ_LIST,
  direction: PJ_DIRECTION,
  coord: PJ_COORD,
): cint {.importc, cdecl, header: "proj.h".}

proc truthOp(ctx: ProjContext, c: Case, allowBallpark: bool): ptr PJ =
  # The same transformation as newTransformer makes, made directly.
  let h = ctx.state.handle
  let s = proj_normalize_for_visualization(h, ctx.newCrs(c.source).pj)
  let d = proj_normalize_for_visualization(h, ctx.newCrs(c.target).pj)
  let opts = allocCStringArray(
    [if allowBallpark: "ALLOW_BALLPARK=YES" else: "ALLOW_BALLPARK=NO", "ONLY_BEST=NO"]
  )
  result = proj_create_crs_to_crs_from_pj(h, s, d, nil, opts.toConst)
  deallocCStringArray(opts)
  proj_destroy(s)
  proj_destroy(d)
  doAssert result != nil, "PROJ could not create a transformation for " & c.source

func finite(v: float): bool =
  v.classify notin {fcNan, fcInf, fcNegInf}

proc runnable(ctx: ProjContext, c: Case, allowBallpark: bool): ptr PJ_OBJ_LIST =
  # The search proj_create_crs_to_crs makes with network off and ONLY_BEST=NO.
  let h = ctx.state.handle
  let s = proj_normalize_for_visualization(h, ctx.newCrs(c.source).pj)
  let d = proj_normalize_for_visualization(h, ctx.newCrs(c.target).pj)
  let f = proj_create_operation_factory_context(h, nil)
  proj_operation_factory_context_set_allow_ballpark_transformations(
    h, f, cint(allowBallpark)
  )
  proj_operation_factory_context_set_spatial_criterion(
    h, f, PROJ_SPATIAL_CRITERION_PARTIAL_INTERSECTION
  )
  proj_operation_factory_context_set_grid_availability_use(
    h, f, PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID
  )
  result = proj_create_operations(h, s, d, f)
  proj_destroy(d)
  proj_destroy(s)
  proj_operation_factory_context_destroy(f)

proc replayFinite(
    ctx: ProjContext, c: Case, allowBallpark: bool, dir: PJ_DIRECTION, point: PJ_COORD
): bool =
  let fresh = truthOp(ctx, c, allowBallpark)
  let p = proj_trans(fresh, dir, point)
  proj_destroy(fresh)
  result = finite(p.v[0]) and finite(p.v[1])

proc point(r: var Rand, c: Case, side: int): (float, float, float) =
  # A point in the direction's box, or north of it up to the case's top, or
  # (one in four) one that fails or sits at a grid's edge.
  let box = c.boxes[side]
  var x = box.x0 + r.rand(1.0) * (box.x1 - box.x0)
  var y = box.y0 + r.rand(1.0) * (box.y1 - box.y0)
  if c.top > 0 and r.rand(7) == 0:
    y = box.y1 + r.rand(1.0) * (c.top - box.y1)
  if r.rand(3) == 0:
    case r.rand(4)
    of 0:
      x = NaN
    of 1:
      y = Inf
    of 2:
      # out of the domain
      (if c.geographic: y = 200.0 else: x = 1e30)
    of 3:
      if c.geographic: # the edges of the CONUS and Alaska grids
        x =
          r.sample([-131.0, -63.0, -194.0, -128.0, -184.0, -184.0]) + r.rand(0.5) - 0.25
        # -184 is 176 E, in an Aleutian operation's area only once wrapped
        if abs(x + 184) <= 0.25:
          y = 52.0 + r.rand(1.0)
    else:
      discard
  (x, y, r.rand(100.0))

suite "operations against PROJ's own answer":
  test "random points, failures among them":
    var r = initRand(20261129)
    var checked, nonFinite, replayCount = 0
    var failedBoth: array[2, array[cases.len, array[2, array[2, int]]]]
      # grid setting, case, ballparks (0: without), direction
    var refused: array[2, array[cases.len, array[2, int]]]
      # grid setting, case, direction
    var accepted, acceptedSuggestions: typeof(refused) # without ballparks
    var mismatches: seq[string]
    var wrapped: array[2, array[2, int]] # grid setting, direction
    for gridIndex, grids in [newSeq[string](), @[gridDir]]:
      for caseIndex, c in cases:
        for allowBallpark in [true, false]:
          let ctx = newProjContext(grids)
          var t: Transformer
          try:
            t = ctx.newTransformer(c.source, c.target, allowBallpark = allowBallpark)
          except ProjOperationError:
            check c.ballparkOnly and not allowBallpark
            continue
          let truth = truthOp(ctx, c, allowBallpark)
          defer:
            proj_destroy(truth)
          let operations = ctx.runnable(c, allowBallpark)
          require operations != nil
          defer:
            proj_list_destroy(operations)
          require proj_list_get_count(operations) > 0
          for dir in [PJ_FWD, PJ_INV]:
            let side = if dir == PJ_FWD: 0 else: 1
            var xs, ys, zs: seq[float]
            for i in 0 ..< perRun:
              let (x, y, z) = r.point(c, side)
              xs.add x
              ys.add y
              zs.add z
            let x0 = xs
            let y0 = ys
            let z0 = zs
            var used = newSeq[int16](xs.len)
            let outcome =
              if dir == PJ_FWD:
                t.transform(xs, ys, zs, used)
              else:
                t.inverse(xs, ys, zs, used)
            var worst = -1.0 # stated accuracy of what PROJ used; -1: none
            var unknown = 0 # points by an operation that states none
            var refusals: seq[PJ_COORD]
            for k in 0 ..< xs.len:
              var pc: PJ_COORD
              pc.v = [x0[k], y0[k], z0[k], NoEpoch]
              let p = proj_trans(truth, dir, pc)
              let ok = finite(p.v[0]) and finite(p.v[1])
              if not (finite(x0[k]) and finite(y0[k])):
                inc nonFinite
                if used[k] != -1:
                  mismatches.add c.source & " " & $dir & " a result for " & $x0[k] & ", " &
                    $y0[k]
              elif not ok:
                inc failedBoth[gridIndex][caseIndex][ord(allowBallpark)][side]
                if used[k] != -1:
                  mismatches.add c.source & " " & $dir & " PROJ failed, not here"
              elif used[k] == -1:
                # Refused here: only without ballparks, outside every area.
                inc refused[gridIndex][caseIndex][side]
                refusals.add pc
                let at = c.source & " " & $dir & " refused " & $x0[k] & ", " & $y0[k]
                if allowBallpark:
                  mismatches.add at & " with ballparks"
                let suggested =
                  proj_get_suggested_operation(ctx.state.handle, operations, dir, pc)
                if suggested != -1:
                  let op = proj_list_get(ctx.state.handle, operations, suggested)
                  mismatches.add at & " but PROJ suggests " & $proj_get_name(op)
                  proj_destroy(op)
              else:
                let op = proj_trans_get_last_used_operation(truth)
                let name = cstr(proj_get_name(op))
                let accuracy = proj_coordoperation_get_accuracy(ctx.state.handle, op)
                proj_destroy(op)
                inc checked
                if accuracy < 0:
                  inc unknown
                worst = max(worst, accuracy)
                if not allowBallpark:
                  inc accepted[gridIndex][caseIndex][side]
                  if proj_list_get_count(operations) > 1:
                    inc acceptedSuggestions[gridIndex][caseIndex][side]
                    if proj_get_suggested_operation(
                      ctx.state.handle, operations, dir, pc
                    ) == -1:
                      mismatches.add c.source & " " & $dir & " accepted " & $x0[k] & ", " &
                        $y0[k] & " but PROJ suggests nothing"
                  if c.geographic and abs(x0[k] + 184) <= 0.25:
                    inc wrapped[gridIndex][side]
                if t.candidates[used[k]].name != name or p.v[0] != xs[k] or
                    p.v[1] != ys[k] or
                    t.candidates[used[k]].accuracy.get(-1.0) != accuracy:
                  mismatches.add c.source & " " & $dir & " at " & $x0[k] & ", " & $y0[k] &
                    ": " & t.candidates[used[k]].name & " / " & name
            if outcome.worstAccuracy.get(-1.0) != worst or
                outcome.unknownAccuracy != unknown:
              mismatches.add c.source & " " & $dir & " accuracy " &
                $outcome.worstAccuracy & ", unknown for " & $outcome.unknownAccuracy &
                "; PROJ: " & $worst & ", unknown for " & $unknown
            let n = min(replays, refusals.len)
            for j in 0 ..< n:
              let pc = refusals[j * refusals.len div n]
              inc replayCount
              if not ctx.replayFinite(c, allowBallpark, dir, pc):
                mismatches.add c.source & " " & $dir & " refused " & $pc.v[0] & ", " &
                  $pc.v[1] & ": PROJ alone fails"
          ctx.state.clearLog()
    checkpoint $mismatches.len & " mismatches, first: " &
      (if mismatches.len > 0: mismatches[0] else: "")
    check mismatches.len == 0
    echo "  ",
      checked, " operations compared, failed in both per case ", failedBoth, ", ",
      nonFinite,
      " not finite in; refused [forward, inverse] per case [without grids, with grids]: ",
      refused, ", ", replayCount, " replayed, wrapped per setting ", wrapped,
      ", accepted without ballparks ", accepted, ", accepted suggestions per case ",
      acceptedSuggestions
    check checked > 10_000
    check nonFinite > 1_000
    for side in 0 .. 1:
      for gridIndex in 0 .. 1:
        check failedBoth[gridIndex][0][0][side] > 20 # NAD27/NAD83 without ballparks
      # Most of these lie so far out that the projection or the grid fails.
      check failedBoth[1][1][0][side] > 200 # Texas with grids, without ballparks
      check failedBoth[1][1][1][side] > 15 # Texas with grids, with ballparks
      # Zero by PROJ's nature, not floored: no Texas point without grids, no
      # NAD27 point with ballparks, and no EPSG:9518 point, whose ballpark
      # operation gives a result for every finite point.
    # EPSG:9518 has only a ballpark operation: without ballparks there is no
    # transformer, so no refusal.
    for side in 0 .. 1:
      check wrapped[0][side] + wrapped[1][side] >= 20
      check acceptedSuggestions[0][1][side] > 200 # Texas without grids
      for gridIndex, setting in refused:
        for caseIndex, c in cases:
          check (accepted[gridIndex][caseIndex][side] > 0) != c.ballparkOnly
        check wrapped[gridIndex][side] > 0
        check acceptedSuggestions[gridIndex][0][side] > 100 # NAD27/NAD83
        check setting[0][side] > 200 # NAD27/NAD83 with and without grids
      check refused[0][1][side] > 200 # Texas without grids
      # With grids, Texas has one operation and PROJ uses it everywhere.
      check refused[1][1][side] == 0
      check acceptedSuggestions[1][1][side] == 0
