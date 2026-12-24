# Every point's operation, as reported, is the one PROJ itself says it used
# (proj_trans_get_last_used_operation on an identical transformation), over
# random points mixed with points that fail, in both directions, with and
# without ballparks.

import std/[math, random, unittest]
import nimProjStatic
import nimProjStatic/private/[abi, core]
import fixtures

type Case = tuple[source, target: string, x0, x1, y0, y1: float, geographic: bool]

const
  cases: array[3, Case] = [
    ("EPSG:4267", "EPSG:4269", -170.0, 20.0, 10.0, 75.0, true),
    ("EPSG:32039", "EPSG:2277", -3e6, 8e6, -2e6, 6e6, false),
    ("EPSG:4979", "EPSG:9518", -180.0, 180.0, -80.0, 80.0, true),
  ]
  perRun = 1000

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

proc point(r: var Rand, c: Case): (float, float, float) =
  # A point in the case's box, or (one in four) one that fails or sits at a
  # grid's edge.
  var x = c.x0 + r.rand(1.0) * (c.x1 - c.x0)
  var y = c.y0 + r.rand(1.0) * (c.y1 - c.y0)
  if r.rand(3) == 0:
    case r.rand(4)
    of 0:
      x = NaN
    of 1:
      y = Inf
    of 2:
      (if c.geographic: y = 200.0 else: x = 1e30)
    # out of the domain
    of 3:
      if c.geographic: # the edges of the CONUS and Alaska grids
        x = r.sample([-131.0, -63.0, -194.0, -128.0]) + r.rand(0.5) - 0.25
    else:
      discard
  (x, y, r.rand(100.0))

suite "operations against PROJ's own answer":
  test "random points, failures among them":
    var r = initRand(20261129)
    var checked, refused, failedBoth = 0
    var mismatches: seq[string]
    for grids in [newSeq[string](), @[gridDir]]:
      for c in cases:
        for allowBallpark in [true, false]:
          let ctx = newProjContext(grids)
          var t: Transformer
          try:
            t = ctx.newTransformer(c.source, c.target, allowBallpark = allowBallpark)
          except ProjOperationError:
            check c.target == "EPSG:9518" and not allowBallpark # only a ballpark
            continue
          let truth = truthOp(ctx, c, allowBallpark)
          check truth != nil
          for dir in [PJ_FWD, PJ_INV]:
            var xs, ys, zs: seq[float]
            for i in 0 ..< perRun:
              let (x, y, z) = r.point(c)
              xs.add x
              ys.add y
              zs.add z
            let x0 = xs
            let y0 = ys
            let z0 = zs
            var used = newSeq[int16](xs.len)
            discard
              if dir == PJ_FWD:
                t.transform(xs, ys, zs, used)
              else:
                t.inverse(xs, ys, zs, used)
            for k in 0 ..< xs.len:
              var pc: PJ_COORD
              pc.v = [x0[k], y0[k], z0[k], NoEpoch]
              let p = proj_trans(truth, dir, pc)
              let ok =
                p.v[0].classify notin {fcNan, fcInf, fcNegInf} and
                p.v[1].classify notin {fcNan, fcInf, fcNegInf}
              if not ok:
                inc failedBoth
                if used[k] != -1:
                  mismatches.add c.source & " " & $dir & " PROJ failed, not here"
              elif used[k] == -1:
                # Refused here: only without ballparks, outside every area.
                inc refused
                if allowBallpark:
                  mismatches.add c.source & " " & $dir & " refused with ballparks"
              else:
                let op = proj_trans_get_last_used_operation(truth)
                let name = cstr(proj_get_name(op))
                proj_destroy(op)
                inc checked
                if t.candidates[used[k]].name != name or p.v[0] != xs[k] or
                    p.v[1] != ys[k]:
                  mismatches.add c.source & " " & $dir & " at " & $x0[k] & ", " & $y0[k] &
                    ": " & t.candidates[used[k]].name & " / " & name
          proj_destroy(truth)
          ctx.state.clearLog()
    checkpoint $mismatches.len & " mismatches, first: " &
      (if mismatches.len > 0: mismatches[0] else: "")
    check mismatches.len == 0
    echo "  ",
      checked, " operations compared, ", refused, " refused, ", failedBoth,
      " failed in both"
    check checked > 10_000
    check failedBoth > 1_000
    check refused > 0
