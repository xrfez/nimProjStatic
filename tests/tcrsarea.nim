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
## counted the point outside the CRS instead. Taking the operation only from the
## first point of an array (`o.points == 1`) gave -1 and mixed after a refused
## one.
##
## Seen to fail for the margin, each with one thing broken: `isClean` asking
## `outsideCrs` (95.5 W not clean), or neither count (Europe clean); no limit
## on the width, or on the height; no tolerance at the margin's end; only the
## first or the last area of a CRS deciding, or giving the distance; only the
## source or the target counted; refusing only from the margin on; an area
## across the antimeridian of negative width; the longitude gap taken one way
## round only; the nearest edge sought at the corners only; projected
## coordinates measured as degrees; the last point's distance kept instead of
## the largest; a latitude of 100 taken for 80 across the pole, or for 90.

import std/[math, options, strutils, unittest]
import nimProjStatic
import nimProjStatic/private/core # the count of areas made

let ctx = newProjContext()
const
  texas = Coord(x: -99.5, y: 30.5)
  europe = Coord(x: 10, y: 50)
  swappedParis = Coord(x: 48.85, y: 2.35)

func besideMeridian(lat, gap: float): float =
  # Metres on a sphere from latitude lat to a meridian gap degrees away.
  6_371_008.8 * arcsin(cos(degToRad(lat)) * sin(degToRad(gap)))

func alongMeridian(gap: float): float =
  6_371_008.8 * degToRad(gap)

func near(a, b: float): bool =
  abs(a - b) <= 0.001 * b

template checkOutside(o: Outcome, far: int, metres: float) =
  # One point, outside: how many are far outside, and how far it is.
  let got = o
  checkpoint $got
  check got.outsideCrs == 1 and got.farOutsideCrs == far
  check got.furthestOutsideCrs.near(metres)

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
      let metres = t.lastOutcome.furthestOutsideCrs
      check metres > 0
      check t.lastOutcome ==
        Outcome(
          points: 1,
          failed: 1,
          outsideCrs: 1,
          farOutsideCrs: 1,
          furthestOutsideCrs: metres,
          operation: -1,
        )
      check t.lastUsedOperation.isNone

    let forward =
      ctx.newTransformer("EPSG:4326", "EPSG:32614", refuseOutsideArea = true)
    let reversed =
      ctx.newTransformer("EPSG:32614", "EPSG:4326", refuseOutsideArea = true)
    checkRefusal(transform, forward, europe)
    checkRefusal(inverse, forward, projectedEurope)
    checkRefusal(transform, reversed, projectedEurope)
    checkRefusal(inverse, reversed, europe)
    # A little outside is refused too, and is not far outside.
    let nearEdge = Coord(x: -95.5, y: 30)
    expect ProjTransformError:
      discard forward.transform(nearEdge)
    checkOutside(forward.lastOutcome, 0, besideMeridian(30, 0.5))
    check forward.lastOutcome.failed == 1
    expect ProjTransformError:
      discard forward.inverse(loose.transform(nearEdge))
    checkOutside(forward.lastOutcome, 0, besideMeridian(30, 0.5))
    check forward.lastOutcome.failed == 1
    check forward.transform(texas) == projectedTexas
    check forward.lastOutcome.isClean

  test "every array overload counts or refuses CRS-area misses in both directions":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projectedTexas = t.transform(texas)
    let projectedEurope = t.transform(europe)
    let europeOutside = t.lastOutcome.furthestOutsideCrs
    check europeOutside > 4_000_000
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
        check o.outsideCrs == 2 and o.farOutsideCrs == 2
        check o.furthestOutsideCrs.near(europeOutside)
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

    # A refused point before the first good one: the operation is the good ones'.
    template checkRefusedFirst(call: untyped, inside, outside: Coord) =
      var xs = [outside.x, inside.x, outside.x, inside.x]
      var ys = [outside.y, inside.y, outside.y, inside.y]
      var used: array[4, int16]
      let o = call(strict, xs, ys, used)
      check o.failed == 2 and o.operation == 0 and not o.mixed
      check used == [-1'i16, 0, -1, 0]

    checkRefusedFirst(transform, texas, europe)
    checkRefusedFirst(inverse, projectedTexas, projectedEurope)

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
        # Not far outside; for EPSG:2393 the operation's area ends too.
        check t.lastOutcome.farOutsideCrs == 0
        check t.lastOutcome.isClean or p == outside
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

  test "a point is far outside from the area's own width or height on":
    # UTM zone 14N: 102 W to 96 W, 0 to 84 N. South and north of it the
    # projection ends before the margin does.
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let reversed = ctx.newTransformer("EPSG:32614", "EPSG:4326")
    for (x, y, far, metres) in [
      (-95.5, 30.0, 0, besideMeridian(30, 0.5)),
      (-90.1, 30.0, 0, besideMeridian(30, 5.9)),
      (-89.9, 30.0, 1, besideMeridian(30, 6.1)),
      (-102.5, 30.0, 0, besideMeridian(30, 0.5)),
      (-107.9, 30.0, 0, besideMeridian(30, 5.9)),
      (-108.1, 30.0, 1, besideMeridian(30, 6.1)),
      (-99.0, -1.0, 0, alongMeridian(1)),
      (-99.0, 85.0, 0, alongMeridian(1)),
      (264.5, 30.0, 0, besideMeridian(30, 0.5)), # 95.5 W
    ]:
      let p = Coord(x: x, y: y)
      let q = t.transform(p)
      checkOutside(t.lastOutcome, far, metres)
      check t.lastOutcome.isClean == (far == 0)
      discard t.inverse(q)
      checkOutside(t.lastOutcome, far, metres)
      check t.lastOutcome.isClean == (far == 0)
      discard reversed.transform(q)
      checkOutside(reversed.lastOutcome, far, metres)
      discard reversed.inverse(p)
      checkOutside(reversed.lastOutcome, far, metres)
    discard t.inverse(t.transform(swappedParis))
    check t.lastOutcome.farOutsideCrs == 1 and not t.lastOutcome.isClean
    check t.lastOutcome.furthestOutsideCrs > 10_000_000
    discard t.transform(texas)
    check t.lastOutcome.farOutsideCrs == 0 and t.lastOutcome.furthestOutsideCrs == 0

  test "a height limits the margin too":
    # NAD83 is 71.5 degrees high: 14.92 N to 86.46 N, 167.65 E to 40.73 W.
    let t = ctx.newTransformer("EPSG:4326", "EPSG:4269")
    discard t.transform(Coord(x: -99, y: -56))
    checkOutside(t.lastOutcome, 0, alongMeridian(70.92))
    discard t.transform(Coord(x: -99, y: -57))
    checkOutside(t.lastOutcome, 1, alongMeridian(71.92))
    for (beyond, far) in [(5e-10, 0), (1e-8, 1)]:
      discard t.transform(Coord(x: -99, y: -56.62 - beyond))
      check t.lastOutcome.farOutsideCrs == far
    # A latitude beyond the pole is not taken for the place across it.
    discard t.transform(Coord(x: 80, y: 100))
    checkOutside(t.lastOutcome, 0, alongMeridian(13.54))

  test "the end of the margin is within it, also back from the projection":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var xs, ys: seq[float]
    for i in 0 .. 800:
      for lon in [-108.0, -90.0]:
        xs.add lon
        ys.add float(i) / 10
    let forward = t.transform(xs, ys)
    check forward.outsideCrs == xs.len and forward.farOutsideCrs == 0
    let backward = t.inverse(xs, ys)
    check backward.outsideCrs == xs.len and backward.farOutsideCrs == 0
    # A rounding error beyond the end is on it, as at the area's edge.
    for (beyond, far) in [(5e-10, 0), (1e-8, 1)]:
      for lon in [-108.0 - beyond, -90.0 + beyond]:
        discard t.transform(Coord(x: lon, y: 30))
        check t.lastOutcome.farOutsideCrs == far

  test "an array tells what its points tell one by one":
    let inDegrees = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projected = ctx.newTransformer("EPSG:32614", "EPSG:3857")
    var points: seq[Coord]
    for lon in [-99.0, -95.5, -89.9, 10.0, -103.0, -100.0]:
      for lat in [-20.0, 1.0, 30.5, 60.0]:
        points.add Coord(x: lon, y: lat)
    template checkSame(call: untyped, t: Transformer, input: seq[Coord]) =
      var outside, far = 0
      var furthest = 0.0
      var xs, ys: seq[float]
      for p in input:
        discard call(t, p)
        let o = t.lastOutcome
        outside += o.outsideCrs
        far += o.farOutsideCrs
        furthest = max(furthest, o.furthestOutsideCrs)
        xs.add p.x
        ys.add p.y
      let o = call(t, xs, ys)
      check outside > far and far > 0 and furthest > 0
      check o.outsideCrs == outside and o.farOutsideCrs == far
      check o.furthestOutsideCrs == furthest

    checkSame(transform, inDegrees, points)
    var inUtm, inMercator: seq[Coord]
    for p in points:
      inUtm.add inDegrees.transform(p)
      inMercator.add projected.transform(inUtm[^1])
    checkSame(inverse, inDegrees, inUtm)
    checkSame(transform, projected, inUtm)
    checkSame(inverse, projected, inMercator)

  test "the margin of an area across the antimeridian":
    # Fiji: 176.81 E to 178.15 W, 5.04 degrees wide.
    let t = ctx.newTransformer("EPSG:4720", "EPSG:3460")
    for (x, far, gap) in [
      (175.0, 0, 1.81),
      (-177.0, 0, 1.15),
      (183.0, 0, 1.15),
      (171.0, 1, 5.81),
      (-172.0, 1, 6.15),
    ]:
      let q = t.transform(Coord(x: x, y: -17))
      checkOutside(t.lastOutcome, far, besideMeridian(-17, gap))
      check t.lastOutcome.isClean == (far == 0)
      discard t.inverse(q)
      checkOutside(t.lastOutcome, far, besideMeridian(-17, gap))

  test "a CRS that states several areas: the nearest one and its margin":
    # EPSG:3021: 13.66 E to 17.73 E, and 10.93 E to 24.17 E.
    let t = ctx.newTransformer("EPSG:4124", "EPSG:3021")
    let projected = ctx.newTransformer("EPSG:3021", "EPSG:3857")
    for (x, far, gap) in [(25.0, 0, 0.83), (37.0, 0, 12.83), (38.0, 1, 13.83)]:
      let q = t.transform(Coord(x: x, y: 60))
      checkOutside(t.lastOutcome, far, besideMeridian(60, gap))
      discard t.inverse(q)
      checkOutside(t.lastOutcome, far, besideMeridian(60, gap))
      if x > 30: # 25 E is within the projected box
        discard projected.transform(q)
        checkOutside(projected.lastOutcome, far, besideMeridian(60, gap))
    # EPSG:6316: 19.5 E to 22.51 E from 41.85 N to 46.19 N, and 20.45 E to
    # 23.04 E from 40.85 N to 42.36 N. Each point is beyond the margin of one
    # area and within that of the other: first the second one, then the first.
    let balkans = ctx.newTransformer("EPSG:3906", "EPSG:6316")
    for (p, gap) in [(Coord(x: 18, y: 45), 1.5), (Coord(x: 25.55, y: 41), 2.51)]:
      let q = balkans.transform(p)
      checkOutside(balkans.lastOutcome, 0, besideMeridian(p.y, gap))
      check balkans.lastOutcome.isClean
      discard balkans.inverse(q)
      checkOutside(balkans.lastOutcome, 0, besideMeridian(p.y, gap))

  test "two projected CRS: far outside one is far, the larger distance counts":
    let inDegrees = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let t = ctx.newTransformer("EPSG:32614", "EPSG:32615") # 15N: 96 W to 90 W
    for (x, far, gap) in [
      (-95.5, 0, 0.5), # outside the source only
      (-96.5, 0, 0.5), # outside the target only
      (-89.0, 1, 7.0), # far outside the source, 1 degree outside the target
      (-103.0, 1, 7.0), # the other way round
      (-80.0, 1, 16.0),
    ]:
      let q = t.transform(inDegrees.transform(Coord(x: x, y: 30)))
      checkOutside(t.lastOutcome, far, besideMeridian(30, gap))
      check t.lastOutcome.isClean == (far == 0)
      discard t.inverse(q)
      checkOutside(t.lastOutcome, far, besideMeridian(30, gap))

  test "an area around the whole world, and one that is not judged":
    let mercator = ctx.newTransformer("EPSG:4326", "EPSG:3857") # to 85.06 N
    let q = mercator.transform(Coord(x: 10, y: 89))
    checkOutside(mercator.lastOutcome, 0, alongMeridian(3.94))
    check mercator.lastOutcome.isClean
    discard mercator.inverse(q)
    checkOutside(mercator.lastOutcome, 0, alongMeridian(3.94))
    let world = ctx.newTransformer("EPSG:4326", "+proj=longlat +datum=WGS84 +type=crs")
    discard world.transform(Coord(x: 10, y: 91))
    check world.lastOutcome.farOutsideCrs == 0
    check world.lastOutcome.furthestOutsideCrs == 0

  test "swapped coordinates in a system of a continent are counted, and clean":
    let t = ctx.newTransformer("EPSG:4258", "EPSG:3035")
    let berlin = Coord(x: 52.5, y: 13.4)
    let q = t.transform(berlin)
    # The area of ETRS89 ends further north than that of EPSG:3035.
    checkOutside(t.lastOutcome, 0, 2_652_000)
    check t.lastOutcome.isClean
    discard t.inverse(q)
    checkOutside(t.lastOutcome, 0, 2_652_000)
    check t.lastOutcome.isClean
    # From WGS 84 the datum operation is a ballpark there, and that is not clean.
    let fromWgs = ctx.newTransformer("EPSG:4326", "EPSG:3035")
    discard fromWgs.transform(berlin)
    checkOutside(fromWgs.lastOutcome, 0, 1_483_000)
    check not fromWgs.lastOutcome.isClean
