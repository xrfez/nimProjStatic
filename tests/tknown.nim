# Conversions with values published by IOGP (EPSG Guidance Note 7-2, the
# worked examples of each method), and round trips.

import std/[math, options, unittest]
import nimProjStatic
import fixtures

suite "published values":
  let ctx = newProjContext()

  test "Popular Visualisation Pseudo-Mercator (GN 7-2)":
    # WGS 84 lat 24°22'54.433"N, lon 100°20'00.000"W.
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    let p = t.transform(Coord(x: -100.33333333, y: 24.38178694))
    check abs(p.x - -11_169_055.58) < 0.01
    check abs(p.y - 2_800_000.00) < 0.01

  test "Transverse Mercator: British National Grid (GN 7-2)":
    # OSGB 1936 lat 50°30'N, lon 0°30'E.
    let t = ctx.newTransformer("EPSG:4277", "EPSG:27700")
    let p = t.transform(Coord(x: 0.5, y: 50.5))
    check abs(p.x - 577_274.99) < 0.01
    check abs(p.y - 69_740.50) < 0.01

  test "Lambert Conic Conformal 2SP: Texas South Central (GN 7-2)":
    # NAD27 lat 28°30'N, lon 96°W, in US survey feet.
    let t = ctx.newTransformer("EPSG:4267", "EPSG:32040")
    let p = t.transform(Coord(x: -96.0, y: 28.5))
    check abs(p.x - 2_963_503.91) < 0.01
    check abs(p.y - 254_759.80) < 0.01
    let op = t.lastUsedOperation
    check op.isSome
    check op.get.accuracy == some(0.0) # a conversion: no datum change

  test "longitude first always, whatever the CRS's own axis order":
    # EPSG:4326 is latitude, longitude; EPSG:2056 (Swiss) is easting first,
    # EPSG:3844 (Stereo 70) northing first: all come out x = east.
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3844")
    let p = t.transform(Coord(x: 26.0, y: 46.0)) # 1° east of the origin
    check p.x > 570_000.0                        # false easting 500 km
    check abs(p.y - 500_000.0) < 2_000.0         # false northing 500 km

  test "round trips":
    let pairs = [("EPSG:4326", "EPSG:32614"), ("EPSG:4326", "EPSG:3857"),
      ("EPSG:4267", "EPSG:32040"), ("EPSG:4277", "EPSG:27700")]
    for (s, d) in pairs:
      let t = ctx.newTransformer(s, d)
      for i in 0 ..< 50:
        let lon = (if s == "EPSG:4277": -5.0 else: -102.0) + 0.1 * float(i)
        let lat = (if s == "EPSG:4277": 50.0 else: 26.0) + 0.05 * float(i)
        let there = t.transform(Coord(x: lon, y: lat))
        let back = t.inverse(there)
        # 1e-9 degree is about 0.1 mm
        check abs(back.x - lon) < 1e-9
        check abs(back.y - lat) < 1e-9

  test "points PROJ cannot transform raise":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    expect ProjTransformError:
      discard t.transform(Coord(x: 0.0, y: 100.0))
    try:
      discard t.transform(Coord(x: 0.0, y: 100.0))
    except ProjTransformError as e:
      check e.code >= 2048 and e.code < 4096
      check e.msg.len > 30
    for bad in [NaN, Inf, -Inf]:
      expect ProjTransformError:
        discard t.transform(Coord(x: bad, y: 1.0))
      expect ProjTransformError:
        discard t.inverse(Coord(x: 1.0, y: bad))
      expect ProjTransformError:
        discard t.transform(Coord(x: 1.0, y: 1.0, z: bad))

  test "no operation":
    let ctx2 = newProjContext()
    expect ProjOperationError:
      # a ballpark is the only way from WGS 84 to a Mars CRS; refuse ballparks
      discard ctx2.newTransformer("EPSG:4326", "IAU_2015:49900",
        allowBallpark = false)
    expect ValueError:
      discard newTransformer(ctx.newCrs("EPSG:4326"), ctx2.newCrs("EPSG:3857"))

  test "the reported accuracy of a datum change":
    # NAD27 to NAD83 in Texas without the NADCON grid: the fallback through
    # WGS 84 states metres, never 0.
    let t = ctx.newTransformer("EPSG:32039", "EPSG:2277")
    discard t.transform(Coord(x: 2_100_000.0, y: 500_000.0))
    let op = t.lastUsedOperation.get
    check op.accuracy.isSome
    check op.accuracy.get >= 1.0
    check metres(1.0) > 0.3
