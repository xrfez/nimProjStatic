## Seen to fail with CRS-area reporting disabled: outside points counted zero.
## The tests also exercise reporting guards at boundaries and for failed points.
##
## Seen to fail, each with one thing broken in transform.nim: only the first
## area of a CRS read (Stockholm counted 1); a usage that is the world, or has
## no area, skipped instead of ending the judging (Europe counted 1); no
## `areaTolerance` (the edge of UTM zone 33 counted 1); the areas made in
## `newTransformer` (`crsAreasMade` went up); the world bounded in `boxOf`
## (latitude 91 counted in `outsideArea`).
## Seen to fail without CRS-area refusal: no point error, and only the NaN
## failed in each strict batch instead of all three outside or invalid points.
## Seen to fail when only the first usage could unbound the CRS (Europe
## counted 1), and when projected target areas were skipped (outsideCrs was 0
## for the point at 92 W in both directions).
## Forcing the policy on refused Europe with only allowBallpark disabled and
## counted three failures in arrays with the policy off. Skipping the CRS
## diagnostic lost the CRS name and code. Always naming the target picked
## WGS 84 in reversed transformers. Always appending the code added empty
## parentheses to the bound CRS name. Skipping strict operation-area refusal
## counted the point outside the CRS instead.

import std/[options, strutils, unittest]
import nimProjStatic
import nimProjStatic/private/core # the count of areas made

let ctx = newProjContext()
const
  texas = Coord(x: -99.5, y: 30.5)
  europe = Coord(x: 10, y: 50)
  swappedParis = Coord(x: 48.85, y: 2.35)

suite "CRS area":
  test "point outcomes, including a projection far beyond its zone":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614", allowBallpark = false)
    check t.lastOutcome.outsideCrs == 0
    for p in [europe, swappedParis, texas]:
      let outside = int(p != texas)
      let projected = t.transform(p)
      check t.lastOutcome.outsideCrs == outside
      check t.lastOutcome.outsideArea == 0 and t.lastOutcome.failed == 0
      check t.lastOutcome.isClean == (outside == 0)
      discard t.inverse(projected)
      check t.lastOutcome.outsideCrs == outside
      check t.lastOutcome.isClean == (outside == 0)
    let reversed = ctx.newTransformer("EPSG:32614", "EPSG:4326")
    let projected = t.transform(europe)
    discard reversed.transform(projected)
    check reversed.lastOutcome.outsideCrs == 1
    discard reversed.inverse(europe)
    check reversed.lastOutcome.outsideCrs == 1

  test "point refusals name the CRS in both directions and CRS orders":
    let loose = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projectedEurope = loose.transform(europe)
    let projectedTexas = loose.transform(texas)
    template checkRefusal(call: untyped, t: Transformer, point: Coord) =
      try:
        discard call(t, point)
        fail()
      except ProjTransformError as e:
        check "outside the area of use of WGS 84 / UTM zone 14N (EPSG:32614)" in e.msg
        check "refused: refuseOutsideArea" in e.msg
      check t.lastOutcome == Outcome(points: 1, failed: 1, outsideCrs: 1, operation: -1)
      check t.lastUsedOperation.isNone

    let forward =
      ctx.newTransformer("EPSG:4326", "EPSG:32614", refuseOutsideArea = true)
    let reversed =
      ctx.newTransformer("EPSG:32614", "EPSG:4326", refuseOutsideArea = true)
    checkRefusal(transform, forward, europe)
    checkRefusal(inverse, forward, projectedEurope)
    checkRefusal(transform, reversed, projectedEurope)
    checkRefusal(inverse, reversed, europe)
    check forward.transform(texas) == projectedTexas
    check forward.lastOutcome.isClean

  test "every array overload counts or refuses CRS-area misses in both directions":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projectedTexas = t.transform(texas)
    let projectedEurope = t.transform(europe)
    template checkArrays(
        call: untyped, tr: Transformer, inside, outside: Coord, strict: bool
    ) =
      for overload in 0 ..< 6:
        var xs = [inside.x, outside.x, outside.x, NaN]
        var ys = [inside.y, outside.y, outside.y, outside.y]
        var zs = [0.0, 0.0, 0.0, 0.0]
        var epochs = [NoEpoch, 2025.0, NoEpoch, NoEpoch]
        var used: array[4, int16]
        let o =
          case overload
          of 0:
            call(tr, xs, ys)
          of 1:
            call(tr, xs, ys, zs)
          of 2:
            call(tr, xs, ys, zs, epochs)
          of 3:
            call(tr, xs, ys, used)
          of 4:
            call(tr, xs, ys, zs, used)
          else:
            call(tr, xs, ys, zs, epochs, used)
        check o.failed == (if strict: 3 else: 1)
        check o.outsideCrs == 2
        check o.outsideArea == 0
        check tr.lastOutcome == o
        if strict:
          check xs[0] != Inf and ys[0] != Inf and o.operation == 0 and not o.mixed
          for i in [1, 2]:
            check xs[i] == Inf and ys[i] == Inf
            if overload notin [0, 3]:
              check zs[i] == Inf
            if overload >= 3:
              check used[i] == -1
          if overload >= 3:
            check used[0] == 0 and used[3] == -1

    checkArrays(transform, t, texas, europe, false)
    checkArrays(inverse, t, projectedTexas, projectedEurope, false)
    let strict = ctx.newTransformer("EPSG:4326", "EPSG:32614", refuseOutsideArea = true)
    checkArrays(transform, strict, texas, europe, true)
    checkArrays(inverse, strict, projectedTexas, projectedEurope, true)

  test "antimeridian and wrapped longitude":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3832")
    var xs = [179.0, -179.0, 181.0, -181.0, 35.0]
    var ys = [0.0, 0.0, 0.0, 0.0, 0.0]
    let forward = t.transform(xs, ys)
    check forward.failed == 0
    check forward.outsideCrs == 1
    let backward = t.inverse(xs, ys)
    check backward.failed == 0
    check backward.outsideCrs == 1

  test "bounds include edges, including both spellings of the date line":
    let utm60 = ctx.newTransformer("EPSG:4326", "EPSG:32660")
    for lon in [174.0, 180.0, -180.0, 540.0]:
      let projected = utm60.transform(Coord(x: lon, y: 0))
      check utm60.lastOutcome.outsideCrs == 0
      discard utm60.inverse(projected)
      check utm60.lastOutcome.outsideCrs == 0

  test "a point a rounding error outside an edge is on it":
    let utm33 = ctx.newTransformer("EPSG:4326", "EPSG:32633")
    discard utm33.transform(Coord(x: 12.0 - 5e-10, y: 50))
    check utm33.lastOutcome.outsideCrs == 0
    discard utm33.transform(Coord(x: 12.0 - 1e-8, y: 50))
    check utm33.lastOutcome.outsideCrs == 1
    # Back from the projection some of these are 2e-15 west of 12 E.
    var xs, ys: seq[float]
    for i in 0 .. 840:
      xs.add 12.0
      ys.add float(i) / 10
    check utm33.transform(xs, ys).outsideCrs == 0
    check utm33.inverse(xs, ys).outsideCrs == 0

  test "a CRS that states several areas: outside is outside all of them":
    # EPSG:3021 and EPSG:2393 state a zone, then the whole country; the two
    # areas of EPSG:6316 overlap, and neither holds the other.
    for (code, inFirst, inSecond, outside) in [
      (
        "EPSG:3021",
        Coord(x: 15, y: 60),
        @[Coord(x: 18, y: 59.3), Coord(x: 12, y: 57.7)], # Stockholm, Gothenburg
        Coord(x: 25, y: 60),
      ),
      (
        "EPSG:2393",
        Coord(x: 27, y: 62),
        @[Coord(x: 22.3, y: 60.45)], # Turku
        Coord(x: 33, y: 62),
      ),
      (
        "EPSG:6316",
        Coord(x: 20, y: 45),
        @[Coord(x: 22.8, y: 41)],
        Coord(x: 20, y: 41.5), # but within the box around both
      ),
    ]:
      let t = ctx.newTransformer("EPSG:4326", code)
      # Neither side in degrees: held against projected boxes.
      let projected = ctx.newTransformer(code, "EPSG:3857")
      for p in @[inFirst] & inSecond & @[outside]:
        let q = t.transform(p)
        check t.lastOutcome.outsideCrs == int(p == outside)
        check t.lastOutcome.isClean == (p != outside)
        discard t.inverse(q)
        check t.lastOutcome.outsideCrs == int(p == outside)
        if p != outside:
          let r = projected.transform(q)
          check projected.lastOutcome.outsideCrs == 0
          discard projected.inverse(r)
          check projected.lastOutcome.outsideCrs == 0
      discard projected.transform(t.transform(europe))
      check projected.lastOutcome.outsideCrs == 1

  test "a CRS is not judged when one of its usages is the world or has no area":
    let wkt = ctx.newCrs("EPSG:32614").toWkt(wkt2019)
    let first = wkt.find("USAGE[")
    require first >= 0
    for (usage, count) in [
      ("SCOPE[\"any\"],AREA[\"Europe\"],BBOX[45,5,55,15]", 0),
      ("SCOPE[\"any\"],AREA[\"South\"],BBOX[-10,5,0,15]", 1),
      ("SCOPE[\"any\"],AREA[\"World.\"],BBOX[-90,-180,90,180]", 0),
      ("SCOPE[\"any\"],AREA[\"without bounds\"]", 0),
      ("SCOPE[\"any\"]", 0),
    ]:
      # The final ID belongs to the CRS and follows the existing USAGE.
      for at in [first, wkt.rfind("ID[")]:
        let twoUsages = wkt[0 ..< at] & "USAGE[" & usage & "]," & wkt[at ..^ 1]
        let t = ctx.newTransformer("EPSG:4326", twoUsages)
        discard t.transform(texas)
        check t.lastOutcome.outsideCrs == 0
        discard t.transform(europe)
        check t.lastOutcome.outsideCrs == count

  test "the areas are made at the first point judged, once":
    let before = crsAreasMade
    let t = ctx.newTransformer("EPSG:32614", "EPSG:3857")
    expect ProjTransformError:
      discard t.transform(Coord(x: NaN, y: 0))
    check crsAreasMade == before
    var xs = [500_000.0, 500_000.0]
    var ys = [3_000_000.0, 3_100_000.0]
    check t.transform(xs, ys).isClean
    check t.inverse(xs, ys).isClean
    check crsAreasMade == before + 1

  test "a compound CRS uses the area of its horizontal part":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:2277+5703")
    for p in [Coord(x: -99.5, y: 30.5), Coord(x: -104, y: 34)]:
      let projected = t.transform(p)
      check t.lastOutcome.failed == 0
      check t.lastOutcome.outsideCrs == int(p.x == -104)
      discard t.inverse(projected)
      check t.lastOutcome.outsideCrs == int(p.x == -104)
    let geographic = ctx.newTransformer("EPSG:4326+5703", "EPSG:32614")
    discard geographic.transform(Coord(x: -102.1, y: 75))
    check geographic.lastOutcome.failed == 0 and geographic.lastOutcome.outsideCrs == 1

  test "a bound CRS uses its base area":
    let base = ctx.newCrs("EPSG:32614").toWkt(wkt2019)
    let wgs = ctx.newCrs("EPSG:4326").toWkt(wkt2019)
    let custom = ctx.newCrs("+proj=utm +zone=14 +ellps=WGS84 +towgs84=0,0,0 +type=crs")
    let wkt = custom.toWkt(wkt2019)
    let operation = wkt.find("ABRIDGEDTRANSFORMATION[")
    require operation >= 0
    let bound = ctx.newCrs(
      "BOUNDCRS[SOURCECRS[" & base & "],TARGETCRS[" & wgs & "]," & wkt[operation ..^ 1]
    )
    let t = newTransformer(ctx.newCrs("EPSG:4326"), bound)
    discard t.transform(europe)
    check t.lastOutcome.outsideCrs == 1
    require bound.id == ""
    let strict =
      newTransformer(ctx.newCrs("EPSG:4326"), bound, refuseOutsideArea = true)
    try:
      discard strict.transform(europe)
      fail()
    except ProjTransformError as e:
      check e.msg.endsWith("of " & bound.name & " (refused: refuseOutsideArea)")

  test "an unstated area and the world are unbounded":
    let custom = "+proj=utm +zone=14 +datum=WGS84 +type=crs"
    let t = ctx.newTransformer("EPSG:4326", custom)
    let projected = t.transform(europe)
    check t.lastOutcome.failed == 0 and t.lastOutcome.outsideCrs == 0
    discard t.inverse(projected)
    check t.lastOutcome.failed == 0 and t.lastOutcome.outsideCrs == 0
    let world = ctx.newTransformer("EPSG:4326", "+proj=longlat +datum=WGS84 +type=crs")
    discard world.transform(Coord(x: 10, y: 91))
    check world.lastOutcome.outsideCrs == 0
    check world.lastOutcome.outsideArea == 0

  test "datum shift inside and outside both areas":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let shifted = t.transform(texas)
    check t.lastOutcome.outsideCrs == 0
    discard t.inverse(shifted)
    check t.lastOutcome.outsideCrs == 0
    discard t.transform(europe)
    check t.lastOutcome.failed == 0 and t.lastOutcome.outsideCrs == 1
    for lat in [11.0, 84.0]:
      # At 11 N only NAD27's bounds include the point. At 84 N only NAD83's do.
      discard t.transform(Coord(x: -99, y: lat))
      check t.lastOutcome.failed == 0 and t.lastOutcome.outsideCrs == 1

  test "projected coordinates on both sides and a geocentric side":
    let inDegrees = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projected = ctx.newTransformer("EPSG:32614", "EPSG:3857")
    let geocentric = ctx.newTransformer("EPSG:32614", "EPSG:4978")
    for p in [texas, Coord(x: -92, y: 30.5)]:
      let input = inDegrees.transform(p)
      for t in [projected.addr, geocentric.addr]:
        let output = t[].transform(input)
        check t[].lastOutcome.outsideCrs == int(p != texas)
        discard t[].inverse(output)
        check t[].lastOutcome.outsideCrs == int(p != texas)
    let inBox = inDegrees.transform(Coord(x: -102.1, y: 75))
    discard projected.transform(inBox)
    check projected.lastOutcome.outsideCrs == 0
    let identity = ctx.newTransformer("EPSG:32614", "EPSG:32614")
    discard identity.transform(Coord(x: 1e20, y: 1e20))
    check identity.lastOutcome.failed == 0 and identity.lastOutcome.outsideCrs == 0

  test "a projected target CRS is checked in both directions":
    let mercator = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    let t = ctx.newTransformer("EPSG:3857", "EPSG:32614")
    let input = mercator.transform(Coord(x: -92, y: 30.5))
    let output = t.transform(input)
    check t.lastOutcome.outsideCrs == 1
    discard t.inverse(output)
    check t.lastOutcome.outsideCrs == 1

  test "a projected box's sampled edge can miss an in-area extremum":
    let fromNad = ctx.newTransformer("EPSG:4269", "EPSG:2277")
    let texasCentral = ctx.newTransformer("EPSG:2277", "EPSG:3857")
    # The southern edge's minimum northing is on the central meridian,
    # between the fixed sample longitudes of the projected box.
    let edge = fromNad.transform(Coord(x: -100.333333333333, y: 29.78))
    discard texasCentral.transform(edge)
    check texasCentral.lastOutcome.outsideCrs == 0

  test "other axes are judged only when a degrees side is available":
    let inGrads = Coord(x: 100, y: 20)
    let projected = ctx.newTransformer("EPSG:4807", "EPSG:3857", allowOtherAxes = true)
    let geographic = ctx.newTransformer("EPSG:4807", "EPSG:4326", allowOtherAxes = true)
    discard projected.transform(inGrads)
    check projected.lastOutcome.failed == 0 and projected.lastOutcome.outsideCrs == 0
    discard geographic.transform(inGrads)
    check geographic.lastOutcome.failed == 0 and geographic.lastOutcome.outsideCrs == 1
    let mercator = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    let krovak = ctx.newTransformer("EPSG:3857", "EPSG:2065", allowOtherAxes = true)
    discard krovak.transform(mercator.transform(Coord(x: 5, y: 49)))
    check krovak.lastOutcome.failed == 0 and krovak.lastOutcome.outsideCrs == 0

  test "an operation refusal does not count as a CRS area warning":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:26914", refuseOutsideArea = true)
    expect ProjTransformError:
      discard t.transform(Coord(x: -94, y: 22))
    check t.lastOutcome.failed == 1 and t.lastOutcome.outsideArea == 1
    check t.lastOutcome.outsideCrs == 0
