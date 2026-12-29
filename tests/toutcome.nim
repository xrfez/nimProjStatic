# How each point was transformed: which operation, a ballpark, outside the
# operation's area, without the epoch a time-dependent operation needs, with
# its height untouched. Never silent, for a point or for arrays.

import std/[options, strutils, unittest]
import nimProjStatic
from nimProjStatic/private/abi import proj_create, proj_destroy
from nimProjStatic/private/core import handle, pj, state
import nimProjStatic/transform {.all.}
import fixtures

let
  texasBox = LonLatBox(west: -106.0, south: 26.0, east: -94.0, north: 36.0)
  texas = Coord(x: -99.0, y: 30.0)
  alaska = Coord(x: -150.0, y: 61.0)
  europe = Coord(x: 10.0, y: 50.0)

  esriUtm32 = """PROJCS["own",GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",
    SPHEROID["WGS_1984",6378137.0,298.257223563]],PRIMEM["Greenwich",0.0],
    UNIT["Degree",0.0174532925199433]],PROJECTION["Transverse_Mercator"],
    PARAMETER["False_Easting",500000.0],PARAMETER["False_Northing",0.0],
    PARAMETER["Central_Meridian",9.0],PARAMETER["Scale_Factor",0.9996],
    PARAMETER["Latitude_Of_Origin",0.0],UNIT["Meter",1.0]]"""

func lonLatWkt(datum, id: string, meridian = "\"Greenwich\",0"): string =
  # A 2D geographic CRS whose DATUM or ENSEMBLE holds `datum` and has the id.
  let keyword = if "MEMBER" in datum: "ENSEMBLE" else: "DATUM"
  "GEOGCRS[\"own\"," & keyword & "[" & datum & ",ID[" & id & "]],PRIMEM[" & meridian &
    """,ANGLEUNIT["degree",0.0174532925199433]],CS[ellipsoidal,2],
    AXIS["latitude",north],AXIS["longitude",east],
    ANGLEUNIT["degree",0.0174532925199433]]"""

const
  wgs84Id = "\"EPSG\",6326"
  wgs84Datum =
    """"World Geodetic System 1984",ELLIPSOID["WGS 84",6378137,298.257223563]"""
  besselEnsemble = """"World Geodetic System 1984 ensemble",
    MEMBER["World Geodetic System 1984 (Transit)"],
    MEMBER["World Geodetic System 1984 (G730)"],
    ELLIPSOID["Bessel 1841",6377397.155,299.1528128],ENSEMBLEACCURACY[2.0]"""

suite "outcome":
  test "an array with a point the operations do not cover":
    # NAD27 -> NAD83: Texas has operations; Europe only the ballpark.
    for grids in [newSeq[string](), @[gridDir]]:
      let t = newProjContext(grids).newTransformer("EPSG:4267", "EPSG:4269")
      var xs = [-99.0, 10.0]
      var ys = [30.0, 50.0]
      var used: array[2, int16]
      let o = t.transform(xs, ys, used)
      check o.points == 2 and o.failed == 0
      check o.ballpark == 1
      check o.mixed and o.operation == -1
      check not t.candidates[used[0]].ballpark
      check t.candidates[used[1]].ballpark
      check xs[1] == 10.0 and ys[1] == 50.0 # the ballpark changes nothing here
      check o.unknownAccuracy == 1
      check o.worstAccuracy == t.candidates[used[0]].accuracy
      check not o.isClean
      check t.lastUsedOperation.get.ballpark # the last point's
      check t.lastOutcome == o
      # The other way round, the last point is Texas: the outcome still
      # tells of the ballpark.
      var xs2 = [10.0, -99.0]
      var ys2 = [50.0, 30.0]
      let o2 = t.transform(xs2, ys2)
      check o2.ballpark == 1 and o2.mixed
      check not t.lastUsedOperation.get.ballpark

  test "the point form tells the same":
    let t = newProjContext([gridDir]).newTransformer("EPSG:4267", "EPSG:4269")
    discard t.transform(texas)
    check t.lastOutcome.isClean
    check t.lastOutcome.points == 1 and not t.lastOutcome.mixed
    check t.candidates[t.lastOutcome.operation].accuracy == some(0.15)
    discard t.transform(europe)
    check t.lastOutcome.ballpark == 1
    check t.candidates[t.lastOutcome.operation].ballpark

  test "an area of interest, then a point outside it":
    let ctx = newProjContext([gridDir])
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269", area = some(texasBox))
    discard t.transform(texas)
    check t.lastOutcome.isClean
    discard t.transform(alaska)
    check t.lastOutcome.ballpark == 1 # what is left for Alaska
    # Refusing ballparks: nothing covers Alaska, the grid does not reach it.
    let strict = ctx.newTransformer(
      "EPSG:4267", "EPSG:4269", area = some(texasBox), allowBallpark = false
    )
    discard strict.transform(texas)
    expect ProjTransformError:
      discard strict.transform(alaska)
    check strict.lastOutcome.failed == 1

  test "allowBallpark = false refuses PROJ's last resort outside every area":
    # Without the grid and ballparks, PROJ would put a European point
    # through the first operation needing no grid, made for North America.
    let t =
      newProjContext().newTransformer("EPSG:4267", "EPSG:4269", allowBallpark = false)
    try:
      discard t.transform(europe)
      fail()
    except ProjTransformError as e:
      check "outside the area of use" in e.msg
    check t.lastOutcome.failed == 1 and t.lastOutcome.outsideArea == 1
    check t.lastUsedOperation.isNone
    var xs = [-99.0, 10.0]
    var ys = [30.0, 50.0]
    var used: array[2, int16]
    let o = t.transform(xs, ys, used)
    check o.failed == 1 and o.outsideArea == 1
    check used[0] >= 0 and used[1] == -1
    check xs[1] == Inf and ys[1] == Inf
    check o.operation == used[0] and not o.mixed
    # Allowed, the same point goes through, and says so.
    let lax = newProjContext().newTransformer("EPSG:4267", "EPSG:4269")
    var hits = 0
    for c in lax.candidates:
      if c.ballpark:
        inc hits
    check hits == 1 # with a ballpark, PROJ uses it there, so not outside
    discard lax.transform(europe)
    check lax.lastOutcome.ballpark == 1 and lax.lastOutcome.outsideArea == 0

  test "the last used operation after a failed point":
    let t = newProjContext().newTransformer("EPSG:4326", "EPSG:32614")
    check t.lastUsedOperation.isNone
    check t.lastOutcome.points == 0
    discard t.transform(Coord(x: -99.0, y: 30.0))
    check t.lastUsedOperation.isSome
    expect ProjTransformError:
      discard t.transform(Coord(x: 0.0, y: 200.0))
    check t.lastUsedOperation.isNone
    check t.lastOutcome.failed == 1 and t.lastOutcome.operation == -1

  test "a time-dependent operation without an epoch":
    # ITRF2014 -> ETRF2000: a 14-parameter Helmert, referenced to 2010.
    let t = newProjContext().newTransformer("EPSG:7912", "EPSG:7931")
    var timed = false
    for c in t.candidates:
      if c.timeDependent:
        timed = true
    check timed
    let p = Coord(x: 10.0, y: 50.0, z: 0.0)
    check p.t == NoEpoch
    let atRef = t.transform(p)
    check t.lastOutcome.noEpoch == 1 and not t.lastOutcome.isClean
    check t.lastUsedOperation.get.timeDependent
    let at2010 = t.transform(Coord(x: 10.0, y: 50.0, z: 0.0, t: 2010.0))
    check t.lastOutcome.noEpoch == 0 and t.lastOutcome.isClean
    let at2025 = t.transform(Coord(x: 10.0, y: 50.0, z: 0.0, t: 2025.0))
    check at2010.t == 2010.0
    # The reference epoch is 2010: without an epoch the result is 2010's.
    check atRef.x == at2010.x and atRef.y == at2010.y
    check abs(at2025.y - at2010.y) > 1e-8 # ETRF drifts by cm over 15 years
    # Arrays: one epoch for all, or one per point.
    var xs = [10.0, 10.0]
    var ys = [50.0, 50.0]
    var zs = [0.0, 0.0]
    check t.transform(xs, ys, zs).noEpoch == 2
    xs = [10.0, 10.0]
    ys = [50.0, 50.0]
    zs = [0.0, 0.0]
    check t.transform(xs, ys, zs, epoch = 2025.0).noEpoch == 0
    check xs[0] == at2025.x and ys[0] == at2025.y
    xs = [10.0, 10.0]
    ys = [50.0, 50.0]
    zs = [0.0, 0.0]
    let o = t.transform(xs, ys, zs, [2010.0, NoEpoch])
    check o.noEpoch == 1
    check ys[0] == at2010.y and ys[1] == atRef.y
    expect ValueError:
      discard t.transform(xs, ys, zs, [2010.0])

  test "a height that is not transformed":
    # Seen to fail with either axis check or the check for a supplied zs removed.
    # WGS 84 (2D) into WGS 84 + EGM2008 height: z comes through as given.
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:9518")
    check t.heightUntransformed
    let p = t.transform(Coord(x: 10.0, y: 50.0, z: 100.0))
    check p.z == 100.0
    check t.lastOutcome.heightUntransformed == 1 and not t.lastOutcome.isClean
    var xs = [10.0]
    var ys = [50.0]
    check t.transform(xs, ys).heightUntransformed == 0 # no height out
    var zs = [100.0]
    check t.transform(xs, ys, zs).heightUntransformed == 1
    # From 3D, the height is transformed (here by a ballpark: no geoid grid).
    let t3 = ctx.newTransformer("EPSG:4979", "EPSG:9518")
    check not t3.heightUntransformed
    discard t3.transform(Coord(x: 10.0, y: 50.0, z: 100.0))
    check t3.lastOutcome.heightUntransformed == 0
    check t3.lastOutcome.ballpark == 1
    # Both directions count it when exactly one CRS has a height.
    discard t.inverse(Coord(x: 10.0, y: 50.0, z: 100.0))
    check t.lastOutcome.heightUntransformed == 1
    let back = ctx.newTransformer("EPSG:9518", "EPSG:4326")
    check back.heightUntransformed
    discard back.inverse(Coord(x: 10.0, y: 50.0, z: 100.0))
    check back.lastOutcome.heightUntransformed == 1

  test "a height the destination cannot hold":
    # Seen to fail with the dimension-loss rule, zero check, direction, or
    # geocentric source omitted. Failed or refused points must never count.
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4979", "EPSG:2056")
    let back = ctx.newTransformer("EPSG:2056", "EPSG:4979")
    let bern = Coord(x: 7.44, y: 46.95, z: 1000.0)
    check t.heightUntransformed
    let swiss = t.transform(bern)
    check swiss.z == bern.z
    check t.lastOutcome.heightUntransformed == 1
    check not t.lastOutcome.isClean

    template checkHeights(tr, convert, p: untyped) =
      for epoch in [NoEpoch, 2025.0]:
        discard tr.convert(Coord(x: p.x, y: p.y, z: p.z, t: epoch))
        check tr.lastOutcome.heightUntransformed == 1
        check not tr.lastOutcome.isClean
        discard tr.convert(Coord(x: p.x, y: p.y, t: epoch))
        check tr.lastOutcome.heightUntransformed == 0
        check tr.lastOutcome.isClean
        expect ProjTransformError:
          discard tr.convert(Coord(x: p.x, y: p.y, z: NaN, t: epoch))
        check tr.lastOutcome.failed == 1 and tr.lastOutcome.heightUntransformed == 0
        var xs = [p.x, p.x, p.x]
        var ys = [p.y, p.y, p.y]
        var zs = [p.z, 0.0, NaN]
        let o = tr.convert(xs, ys, zs, epoch = epoch)
        check o.failed == 1 and o.heightUntransformed == 1
        check tr.lastOutcome == o
        xs = [p.x, p.x, p.x]
        ys = [p.y, p.y, p.y]
        zs = [p.z, 0.0, 0.0]
        var used: array[3, int16]
        let timed = tr.convert(xs, ys, zs, [2025.0, NoEpoch, 2026.0], used)
        check timed.failed == 0 and timed.heightUntransformed == 1
        check not timed.isClean and tr.lastOutcome == timed
        xs = [p.x, p.x, p.x]
        ys = [p.y, p.y, p.y]
        let noZ = tr.convert(xs, ys, used, epoch = epoch)
        check noZ.heightUntransformed == 0 and noZ.isClean
        check tr.lastOutcome == noZ

    checkHeights(t, transform, bern)
    checkHeights(back, inverse, bern)
    discard t.inverse(swiss)
    check t.lastOutcome.heightUntransformed == 1
    discard back.transform(swiss)
    check back.lastOutcome.heightUntransformed == 1

    template checkRefused(tr, convert: untyped) =
      expect ProjTransformError:
        discard tr.convert(Coord(x: 2.35, y: 48.86, z: bern.z))
      check tr.lastOutcome.failed == 1 and tr.lastOutcome.heightUntransformed == 0
      var xs = [bern.x, 2.35, bern.x]
      var ys = [bern.y, 48.86, 100.0]
      var zs = [bern.z, bern.z, bern.z]
      let refused = tr.convert(xs, ys, zs)
      check refused.failed == 2 and refused.heightUntransformed == 1
      check refused.outsideArea + refused.outsideCrs == 1

    let strict = ctx.newTransformer("EPSG:4979", "EPSG:2056", refuseOutsideArea = true)
    let strictBack =
      ctx.newTransformer("EPSG:2056", "EPSG:4979", refuseOutsideArea = true)
    checkRefused(strict, transform)
    checkRefused(strictBack, inverse)

    let horizontal = ctx.newTransformer("EPSG:4326", "EPSG:2056")
    check not horizontal.heightUntransformed
    check horizontal.transform(bern).z == bern.z
    check horizontal.lastOutcome.heightUntransformed == 0
    check horizontal.lastOutcome.isClean
    let compound = ctx.newTransformer("EPSG:4979", "EPSG:2056+5728")
    check not compound.heightUntransformed
    discard compound.transform(bern)
    check compound.lastOutcome.failed == 0 and
      compound.lastOutcome.heightUntransformed == 0
    # Seen to fail when a destination with only a height axis counts as 2D.
    let vertical = ctx.newTransformer("EPSG:4979", "EPSG:5728", allowOtherAxes = true)
    check not vertical.heightUntransformed
    discard vertical.transform(bern)
    check vertical.lastOutcome.heightUntransformed == 0

  test "the array form reports what PROJ did, point by point":
    # Every point, over a continent, against PROJ's own transform of it.
    let t = newProjContext([gridDir]).newTransformer("EPSG:4267", "EPSG:4269")
    var xs, ys: seq[float]
    for i in 0 ..< 40:
      for j in 0 ..< 40:
        let jj =
          if i mod 2 == 0:
            j
          else:
            39 - j # back and forth
        xs.add -170.0 + 190.0 * float(jj) / 39.0
        ys.add 10.0 + 65.0 * float(i) / 39.0
    let x0 = xs
    let y0 = ys
    var used = newSeq[int16](xs.len)
    let o = t.transform(xs, ys, used)
    check o.mixed
    for k in 0 ..< xs.len:
      let p = t.transform(Coord(x: x0[k], y: y0[k]))
      check p.x == xs[k] and p.y == ys[k]
      check t.lastOutcome.operation == used[k]

  test "a failed point does not hide the operation PROJ moved to":
    # The NaN makes PROJ switch to its last resort; the next point uses it
    # without PROJ saying so again.
    let t = newProjContext([gridDir]).newTransformer("EPSG:4267", "EPSG:4269")
    var xs = [-99.0, NaN, -140.0] # Texas, a NaN, the Pacific off Canada
    var ys = [30.0, NaN, 50.0]
    var used: array[3, int16]
    let o = t.transform(xs, ys, used)
    let alone = newProjContext([gridDir]).newTransformer("EPSG:4267", "EPSG:4269")
    var x1 = [-140.0]
    var y1 = [50.0]
    var u1: array[1, int16]
    let o1 = alone.transform(x1, y1, u1)
    check t.candidates[used[2]].name == alone.candidates[u1[0]].name
    check o.worstAccuracy == o1.worstAccuracy and o.outsideArea == 0
    check x1[0] == xs[2] and y1[0] == ys[2]
    # The point form, after a transform that raised.
    discard t.transform(Coord(x: -99.0, y: 30.0))
    expect ProjTransformError:
      discard t.transform(Coord(x: NaN, y: NaN))
    discard t.transform(Coord(x: -140.0, y: 50.0))
    check t.lastUsedOperation.get.name == alone.candidates[u1[0]].name
    check t.lastOutcome.worstAccuracy == o1.worstAccuracy

  test "a sole operation outside its stated area":
    # WGS 84 -> NAD83 / UTM 14N: one operation, which PROJ uses everywhere;
    # south of 23.81 N is outside its stated area (deep Gulf water here).
    for bp in [true, false]:
      let t =
        newProjContext().newTransformer("EPSG:4326", "EPSG:26914", allowBallpark = bp)
      var runnable = 0
      for c in t.candidates:
        if c.available:
          inc runnable
      check runnable == 1
      let p = t.transform(Coord(x: -94.0, y: 22.0))
      check abs(p.x) < 1e7 and t.lastOutcome.outsideArea == 1
      check t.lastOutcome.failed == 0
    let strict = newProjContext().newTransformer(
        "EPSG:4326", "EPSG:26914", refuseOutsideArea = true
      )
    discard strict.transform(Coord(x: -99.0, y: 30.0))
    check strict.lastOutcome.isClean
    try:
      discard strict.transform(Coord(x: -94.0, y: 22.0))
      fail()
    except ProjTransformError as e:
      check "refuseOutsideArea" in e.msg
    var xs = [-99.0, -94.0]
    var ys = [30.0, 22.0]
    let o = strict.transform(xs, ys)
    check o.failed == 1 and o.outsideArea == 1 and xs[1] == Inf

  test "a geocentric CRS computes Z":
    # Its Z is computed from z, taken as the ellipsoidal height.
    let ctx = newProjContext()
    let t = ctx.newTransformer("EPSG:4326", "EPSG:4978")
    check not t.heightUntransformed
    let a = t.transform(Coord(x: 0.0, y: 0.0, z: 0.0))
    let b = t.transform(Coord(x: 0.0, y: 0.0, z: 100.0))
    check abs(b.x - a.x - 100.0) < 1e-6
    check t.lastOutcome.heightUntransformed == 0

  test "GPS height is retained by a conversion on the same datum":
    # Fails with the original dimension-only rule or without checking each
    # step of a concatenated operation.
    let ctx = newProjContext()
    let gps = Coord(x: 8.2, y: 47.0, z: 1000.0)
    let xyz = ctx.newTransformer("EPSG:4979", "EPSG:4978").transform(gps)
    for (source, input) in [("EPSG:4979", gps), ("EPSG:4978", xyz)]:
      for target in ["EPSG:4326", "EPSG:32632"]:
        checkpoint source & " to " & target
        let t = ctx.newTransformer(source, target)
        let back = ctx.newTransformer(target, source, refuseOutsideArea = true)
        check not t.heightUntransformed
        template checkHeight(tr, convert: untyped) =
          let p = tr.convert(input)
          check abs(p.z - gps.z) < 1e-6
          check tr.lastOutcome.heightUntransformed == 0
          var xs = [input.x]
          var ys = [input.y]
          var zs = [input.z]
          let o = tr.convert(xs, ys, zs)
          check o.heightUntransformed == 0
          check tr.lastOutcome == o
          xs = [input.x]
          ys = [input.y]
          zs = [input.z]
          var used: array[1, int16]
          let timed = tr.convert(xs, ys, zs, [2025.0], used)
          check timed.heightUntransformed == 0
          check abs(zs[0] - gps.z) < 1e-6
          check timed.isClean

        checkHeight(t, transform)
        checkHeight(back, inverse)

  test "geocentric height is counted when the operation changes datum":
    # A chain can contain conversions and still change datum. Even a
    # zero-shift transformation to a different datum is not a conversion.
    let ctx = newProjContext()
    let xyz = ctx.newTransformer("EPSG:4979", "EPSG:4978").transform(
        Coord(x: 8.2, y: 47.0, z: 1000.0)
      )
    for target in ["EPSG:2056", "EPSG:4258"]:
      checkpoint target
      let t = ctx.newTransformer("EPSG:4978", target)
      let back = ctx.newTransformer(target, "EPSG:4978")
      check t.heightUntransformed
      discard t.transform(xyz)
      check t.lastOutcome.heightUntransformed == 1 and not t.lastOutcome.isClean
      var xs = [xyz.x]
      var ys = [xyz.y]
      var zs = [xyz.z]
      let o = back.inverse(xs, ys, zs)
      check o.heightUntransformed == 1 and not o.isClean
    # Seen to fail when only the outer CRS type is checked for geocentric XYZ.
    let bound = ctx.newTransformer(
      "+proj=geocent +ellps=GRS80 +towgs84=1,2,3 +units=m +type=crs", "EPSG:4326"
    )
    check bound.heightUntransformed
    discard bound.transform(xyz)
    check bound.lastOutcome.heightUntransformed == 1
    discard bound.transform(Coord(x: 6_379_137.0))
    check bound.lastOutcome.heightUntransformed == 0

  test "WGS 84 projections from PROJ strings report zero accuracy":
    # Fails when the raw unknown accuracy of a conversion is reported; from
    # EPSG:4979 and EPSG:4978 when the ensemble and the datum of WGS 84 are
    # compared strictly.
    let ctx = newProjContext()
    let toXyz = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    for (definition, code, point) in [
      (
        "+proj=utm +zone=31 +datum=WGS84 +type=crs",
        "EPSG:32631",
        Coord(x: 4.0, y: 46.0),
      ),
      (
        "+proj=tmerc +lat_0=0 +lon_0=3 +k=0.9996 +x_0=500000 +y_0=0 " &
          "+datum=WGS84 +type=crs",
        "EPSG:32631",
        Coord(x: 4.0, y: 46.0),
      ),
      (
        "+proj=aeqd +lat_0=53 +lon_0=24 +x_0=5837287.82 +y_0=2121415.696 " &
          "+datum=WGS84 +type=crs",
        "EPSG:27704",
        Coord(x: 25.0, y: 54.0),
      ),
    ]:
      checkpoint definition
      let t = ctx.newTransformer("EPSG:4326", definition)
      let expected = ctx.newTransformer("EPSG:4326", code).transform(point)
      let p = t.transform(point)
      check abs(p.x - expected.x) < 1e-6 and abs(p.y - expected.y) < 1e-6
      check t.lastOutcome.isClean and t.lastOutcome.worstAccuracy == some(0.0)
      check t.lastUsedOperation.get.accuracy == some(0.0)
      check t.candidates[t.lastOutcome.operation].accuracy == some(0.0)
      let gps = Coord(x: point.x, y: point.y, z: 1000.0)
      for (source, input) in [("EPSG:4979", gps), ("EPSG:4978", toXyz.transform(gps))]:
        checkpoint source
        let high = ctx.newTransformer(source, definition)
        let q = high.transform(input)
        check abs(q.x - expected.x) < 1e-6 and abs(q.y - expected.y) < 1e-6
        check abs(q.z - 1000.0) < 1e-6
        check not high.heightUntransformed
        check high.lastOutcome.heightUntransformed == 0 and high.lastOutcome.isClean
        check high.lastOutcome.worstAccuracy == some(0.0)

  test "WGS 84 is one datum, as ensemble and as datum":
    # EPSG's systems have the ensemble EPSG:6326, a PROJ string or a .prj the
    # datum EPSG:6326. Fails when the two datums are compared strictly, and the
    # .prj also when the prime meridians are ("Degree" is not "degree").
    let ctx = newProjContext()
    let gps = Coord(x: 8.2, y: 47.0, z: 1000.0)
    let xyz = ctx.newTransformer("EPSG:4979", "EPSG:4978").transform(gps)
    for (source, input) in [("EPSG:4979", gps), ("EPSG:4978", xyz)]:
      for (target, z) in [
        ("+proj=longlat +datum=WGS84 +type=crs", gps.z),
        ("+proj=geocent +datum=WGS84 +type=crs", xyz.z),
        (lonLatWkt(wgs84Datum, wgs84Id), gps.z),
        (esriUtm32, gps.z),
      ]:
        checkpoint source & " to " & target
        let t = ctx.newTransformer(source, target)
        let back = ctx.newTransformer(target, source)
        check not t.heightUntransformed
        template checkClean(tr, convert: untyped) =
          check abs(tr.convert(input).z - z) < 1e-6
          check tr.lastOutcome.isClean
          check tr.lastOutcome.worstAccuracy == some(0.0)
          var xs = [input.x]
          var ys = [input.y]
          var zs = [input.z]
          let o = tr.convert(xs, ys, zs)
          check o.isClean and o.worstAccuracy == some(0.0)

        checkClean(t, transform)
        checkClean(back, inverse)

  test "a datum near to another one is still another datum":
    # The two WKTs fail when their guard in haveSameDatum is removed: the
    # authority of the id, the ellipsoid.
    let ctx = newProjContext()
    let place = Coord(x: 8.2, y: 47.0, z: 1000.0)
    for (source, target) in [
      ("EPSG:4979", "EPSG:9057"), # WGS 84 (G1762)
      ("EPSG:4979", "EPSG:9755"), # WGS 84 (G2139)
      ("EPSG:7912", "EPSG:9990"), # ITRF2014, ITRF2020
      ("EPSG:4979", lonLatWkt(wgs84Datum, "\"MINE\",6326")),
      ("EPSG:4979", lonLatWkt(besselEnsemble, wgs84Id)),
    ]:
      checkpoint source & " to " & target
      let t = ctx.newTransformer(source, target)
      check t.heightUntransformed
      discard t.transform(place)
      check t.lastOutcome.heightUntransformed == 1 and not t.lastOutcome.isClean
    let nad = ctx.newTransformer("EPSG:6319", "EPSG:4269") # NAD83(2011), NAD83
    discard nad.transform(Coord(x: texas.x, y: texas.y, z: 1000.0))
    check nad.lastOutcome.heightUntransformed == 1

  test "one datum id with another ellipsoid or prime meridian is not one datum":
    # Each line fails when its guard in haveSameDatum is removed. PROJ calls
    # most such operations a ballpark, which would hide that: asked directly.
    let ctx = newProjContext()
    proc same(a, b: string): bool =
      haveSameDatum(ctx.state.handle, ctx.newCrs(a).pj, ctx.newCrs(b).pj)

    let wgs84 = lonLatWkt(wgs84Datum, wgs84Id)
    check same("EPSG:4326", wgs84) and same(wgs84, "EPSG:4326")
    check not same("EPSG:4326", lonLatWkt(besselEnsemble, wgs84Id))
    check not same("EPSG:4326", lonLatWkt(wgs84Datum, wgs84Id, "\"Paris\",2.33722917"))
    check not same("EPSG:4326", lonLatWkt(wgs84Datum, "\"MINE\",6326"))
    check not same("EPSG:4326", "EPSG:9057") # by the code of the id alone
    # Six centimetres apart, and equivalent for PROJ.
    check not same(
      lonLatWkt(
        """"Carthage",ELLIPSOID["Clarke 1880 (IGN)",6378249.2,293.466021293627]""",
        "\"EPSG\",6223",
      ),
      lonLatWkt(
        """"Carthage",ELLIPSOID["Clarke 1880 mod.",6378249.145,293.4663]""",
        "\"EPSG\",6223",
      ),
    )

  test "geocentric WGS 84 conversions report zero accuracy":
    # Fails when PROJ's geographic/geocentric conversion keeps unknown accuracy.
    let ctx = newProjContext()
    let gps = Coord(x: 8.2, y: 47.0, z: 1000.0)
    let geocentric = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    let xyz = geocentric.transform(gps)
    check geocentric.lastOutcome.isClean
    for target in ["EPSG:4979", "EPSG:4326", "EPSG:32632"]:
      checkpoint target
      let t = ctx.newTransformer("EPSG:4978", target)
      var xs = [xyz.x]
      var ys = [xyz.y]
      var zs = [xyz.z]
      let o = t.transform(xs, ys, zs)
      check abs(zs[0] - gps.z) < 1e-6
      check o.isClean and o.worstAccuracy == some(0.0)
      check t.lastUsedOperation.get.accuracy == some(0.0)

  test "an unidentified datum keeps unknown accuracy":
    # Fails if conversions of unknown datums or ballparks acquire zero accuracy.
    let ctx = newProjContext()
    let point = Coord(x: 4.0, y: 46.0)
    let unknown = "+proj=utm +zone=31 +ellps=GRS80 +type=crs"
    for source in ["EPSG:4326", "+proj=longlat +ellps=GRS80 +type=crs"]:
      let t = ctx.newTransformer(source, unknown)
      discard t.transform(point)
      check t.lastOutcome.failed == 0 and t.lastOutcome.unknownAccuracy == 1
      check not t.lastOutcome.isClean and t.lastUsedOperation.get.accuracy.isNone

  test "matching datum metadata alone cannot prove a conversion":
    # Fails if the classifier accepts a nonzero geographic offset just
    # because both endpoint CRS carry the same datum, or accepts a ballpark no-op.
    let ctx = newProjContext()
    let crs = ctx.newCrs("+proj=longlat +datum=WGS84 +type=crs").toWkt
    let h = ctx.state.handle
    for offset in [0, 1]:
      let wkt =
        "COORDINATEOPERATION[\"Shift on WGS 84\",SOURCECRS[" & crs & "],TARGETCRS[" & crs &
        "]," & """
        METHOD["Geographic2D offsets",ID["EPSG",9619]],
        PARAMETER["Latitude offset",""" &
        $offset & """,
          ANGLEUNIT["arc-second",4.84813681109536E-06],ID["EPSG",8601]],
        PARAMETER["Longitude offset",0,
          ANGLEUNIT["arc-second",4.84813681109536E-06],ID["EPSG",8602]]]
        """
      let op = proj_create(h, wkt.cstring)
      require op != nil
      defer:
        proj_destroy(op)
      check preservesDatum(h, op, ballpark = false) == (offset == 0)
      check not preservesDatum(h, op, ballpark = true)

  test "a NAD27 datum change to NAD83 / UTM keeps its stated accuracy":
    # Fails if zero replaces a stated accuracy or projection hides a datum change.
    let t = newProjContext([gridDir]).newTransformer("EPSG:4267", "EPSG:26914")
    discard t.transform(texas)
    check t.lastOutcome.isClean and t.lastOutcome.worstAccuracy == some(0.15)

  test "the world is unbounded, as PROJ has it":
    # A ballpark's area is the world; PROJ takes it for a latitude of 91 too.
    let t = newProjContext().newTransformer("EPSG:4267", "EPSG:4269")
    var xs = [-99.0]
    var ys = [91.0]
    let o = t.transform(xs, ys)
    check o.failed == 0 and o.ballpark == 1 and o.outsideArea == 0
