## Seen to fail with CRS-area reporting disabled: outside points counted zero.
## The tests also exercise reporting guards at boundaries and for failed points.

import std/[strutils, unittest]
import nimProjStatic

let ctx = newProjContext()
const
  texas = Coord(x: -99.5, y: 30.5)
  europe = Coord(x: 10, y: 50)
  swappedParis = Coord(x: 48.85, y: 2.35)

suite "CRS area":
  test "point outcomes, including a projection far beyond its zone":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614", refuseOutsideArea = true)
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

  test "every array overload counts successes in both directions":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projectedTexas = t.transform(texas)
    let projectedEurope = t.transform(europe)
    template checkArrays(call: untyped, inside, outside: Coord) =
      for overload in 0 ..< 6:
        var xs = [inside.x, outside.x, outside.x, NaN]
        var ys = [inside.y, outside.y, outside.y, outside.y]
        var zs = [0.0, 0.0, 0.0, 0.0]
        var epochs = [NoEpoch, 2025.0, NoEpoch, NoEpoch]
        var used: array[4, int16]
        let o =
          case overload
          of 0:
            call(t, xs, ys)
          of 1:
            call(t, xs, ys, zs)
          of 2:
            call(t, xs, ys, zs, epochs)
          of 3:
            call(t, xs, ys, used)
          of 4:
            call(t, xs, ys, zs, used)
          else:
            call(t, xs, ys, zs, epochs, used)
        check o.failed == 1
        check o.outsideCrs == 2
        check t.lastOutcome == o

    checkArrays(transform, texas, europe)
    checkArrays(inverse, projectedTexas, projectedEurope)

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
