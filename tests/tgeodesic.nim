## geodesic and geodesicPoint: distance and direction on the ellipsoid.
##
## Each check was seen to fail with the code broken, one guard at a time: the
## compound and bound CRS not taken apart, the geographic kind not tested, a
## derived geographic CRS let through, each of the three point checks and the
## azimuth and distance check removed, the remainder of the longitude and of
## the azimuth left out. Also with azimuth2 turned back, z and t not given
## back, and the thread check taken out of both `ctxOf` and `pj`. Also the east
## sign of a west-counting CRS (x negated: the east test fails), and the
## planetocentric and derived refusals (each branch removed in turn: the test
## fails with a message missing its reason). The distance of a point to itself
## is below 1e-9 m, not 0: seen to fail when that bound asked for a distance
## below 0.

import std/[math, random, strutils, typedthreads, unittest]
import nimProjStatic

const
  usMile = 1609.347218694437 # PROJ's us-mi, in metres
  parisMeridian = 2.33722917 # degrees east of Greenwich (EPSG:8903)
  halfMeridian = 20_003_931.458625447 # WGS 84, pole to pole, metres

func dms(d, m: int, s: float): float =
  float(d) + m / 60 + s / 3600

func turned(a, b: float): float =
  # How far the angle a is from b, in degrees.
  abs(floorMod(a - b + 180.0, 360.0) - 180.0)

type Foreign = object
  crs: ptr Crs
  refused: int

proc useForeign(f: ptr Foreign) {.thread.} =
  try:
    discard f.crs[].geodesic(Coord(), Coord(x: 1))
  except ProjThreadError:
    inc f.refused
  try:
    discard f.crs[].geodesicPoint(Coord(), 0, 1)
  except ProjThreadError:
    inc f.refused

proc refusal(c: Crs, a, b: Coord): string =
  # The ValueError's message; "" when there is a value.
  try:
    discard c.geodesic(a, b)
    result = ""
  except ValueError as e:
    result = e.msg

proc refusal(c: Crs, a: Coord, azimuth, distance: float): string =
  try:
    discard c.geodesicPoint(a, azimuth, distance)
    result = ""
  except ValueError as e:
    result = e.msg

suite "geodesic":
  let ctx = newProjContext()
  let wgs = ctx.newCrs("EPSG:4326")

  test "Boston to Portland, PROJ's geod manual":
    # man geod, "EXAMPLES": +ellps=clrk66 +units=us-mi, from 42d15'N 71d07'W to
    # 45d31'N 123d41'W: -66d31'50.141" 75d39'13.083" (back) 2587.504; and from
    # Boston with that azimuth and distance, 45d31'0.003"N 123d40'59.985"W.
    let c = ctx.newCrs("+proj=longlat +ellps=clrk66 +type=crs")
    let boston = Coord(x: -dms(71, 7, 0), y: dms(42, 15, 0))
    let portland = Coord(x: -dms(123, 41, 0), y: dms(45, 31, 0))
    let azimuth = -dms(66, 31, 50.141)
    let g = c.geodesic(boston, portland)
    check abs(g.distance / usMile - 2587.504) < 0.0005
    check abs(g.azimuth1 - azimuth) < 0.0005 / 3600
    check turned(g.azimuth2 + 180, dms(75, 39, 13.083)) < 0.0005 / 3600
    let p = c.geodesicPoint(boston, azimuth, 2587.504 * usMile)
    check abs(p.y - dms(45, 31, 0.003)) < 0.0005 / 3600
    check abs(p.x + dms(123, 40, 59.985)) < 0.0005 / 3600

  test "a degree of the meridian, PROJ's test_c_api.cpp":
    # proj_geod on EPSG:4326 from (2, 49) to (2, 50) expects 111219.409 m.
    let g = wgs.geodesic(Coord(x: 2, y: 49), Coord(x: 2, y: 50))
    check abs(g.distance - 111_219.409) < 0.001
    check g.azimuth1 == 0 and g.azimuth2 == 0

  test "there and back again, random pairs":
    var rng = initRand(1)
    for i in 1 .. 300:
      let a = Coord(x: rng.rand(-180.0 .. 180.0), y: rng.rand(-90.0 .. 90.0))
      let b = Coord(x: rng.rand(-180.0 .. 180.0), y: rng.rand(-90.0 .. 90.0))
      let g = wgs.geodesic(a, b)
      let p = wgs.geodesicPoint(a, g.azimuth1, g.distance)
      checkpoint $a & " " & $b
      check wgs.geodesic(p, b).distance < 0.001
      let back = wgs.geodesic(b, a)
      check abs(back.distance - g.distance) < 0.001
      check turned(back.azimuth1, g.azimuth2 + 180) < 1e-6

  test "a prime meridian that is not Greenwich, a CRS in grads":
    let paris = ctx.newCrs("EPSG:4807") # NTF (Paris), grads
    let greenwich = ctx.newCrs("EPSG:4275") # NTF
    let a = Coord(x: 0, y: 49)
    let b = Coord(x: 3, y: 50)
    let shifted = proc(p: Coord): Coord =
      Coord(x: p.x + parisMeridian, y: p.y)
    let g = paris.geodesic(a, b)
    let h = greenwich.geodesic(shifted(a), shifted(b))
    check abs(g.distance - h.distance) < 1e-6
    check turned(g.azimuth1, h.azimuth1) < 1e-9
    # Degrees, not grads: a degree of latitude is 111 km, a grad 100 km.
    check abs(paris.geodesic(a, Coord(x: 0, y: 50)).distance - 111_219.7) < 1
    let p = paris.geodesicPoint(a, g.azimuth1, g.distance)
    check abs(p.x - 3) < 1e-9 and abs(p.y - 50) < 1e-9

  test "every kind of geographic CRS":
    let a = Coord(x: 2, y: 49)
    let b = Coord(x: 2, y: 50)
    for def in [
      "EPSG:4979", # 3D
      "EPSG:4326+5773", # compound
      "EPSG:9518", # compound, from the database
    ]:
      check abs(ctx.newCrs(def).geodesic(a, b).distance - 111_219.409) < 0.001
    let bound = ctx.newCrs("+proj=longlat +ellps=intl +towgs84=1,2,3 +type=crs")
    check abs(bound.geodesic(a, b).distance - 111_223.358) < 0.001
    let p = ctx.newCrs("EPSG:4326+5773").geodesicPoint(a, 0, 111_219.409)
    check abs(p.y - 50) < 1e-8
    # A sphere of another body: a degree is its radius times a degree.
    let mars = ctx.newCrs("IAU_2015:49900")
    check abs(mars.geodesic(a, b).distance - degToRad(3_396_190.0)) < 0.001

  test "the same point twice":
    let a = Coord(x: 3, y: 4)
    # Not 0: a joined multiplication and addition can leave up to about 2e-10 m.
    let g = wgs.geodesic(a, a)
    check g.distance < 1e-9
    check g.azimuth1 == 180 and g.azimuth2 == 180
    check abs(wgs.geodesicPoint(a, 37, 0).y - 4) < 1e-12
    # South of the equator the same point gives 0, not 180.
    let south = Coord(x: 3, y: -4)
    let s = wgs.geodesic(south, south)
    check s.distance < 1e-9
    check s.azimuth1 == 0 and s.azimuth2 == 0

  test "x is east positive, also where the CRS counts longitude west":
    # IAU_2015:49901 (Mars Ographic) counts longitude west, its axis is west.
    let mars = ctx.newCrs("IAU_2015:49901")
    let g = mars.geodesic(Coord(x: 0, y: 0), Coord(x: 1, y: 0))
    check turned(g.azimuth1, 90) < 1e-9
    check mars.geodesicPoint(Coord(), 90, 1000).x > 0
    check turned(mars.geodesic(Coord(x: 1, y: 0), Coord()).azimuth1, -90) < 1e-9

  test "the poles":
    let north = Coord(x: 0, y: 90)
    let south = Coord(x: 50, y: -90)
    check abs(wgs.geodesic(north, south).distance - halfMeridian) < 0.001
    check wgs.geodesic(north, Coord(x: 40, y: 90)).distance < 0.001
    let g = wgs.geodesic(north, Coord(x: 90, y: 0))
    check abs(g.distance - halfMeridian / 2) < 0.001
    check turned(g.azimuth1, 90) < 1e-9 and turned(g.azimuth2, 180) < 1e-9
    # The azimuth at a pole counts from the meridian given: from longitude 0,
    # 90 leads down the meridian of 90 east.
    let p = wgs.geodesicPoint(north, 90, halfMeridian / 2)
    check abs(p.x - 90) < 1e-9 and abs(p.y) < 1e-8

  test "opposite points":
    for (a, b) in [
      (Coord(x: 0, y: 0), Coord(x: 180, y: 0)),
      (Coord(x: 0, y: 30), Coord(x: 180, y: -30)),
    ]:
      let g = wgs.geodesic(a, b)
      check abs(g.distance - halfMeridian) < 0.001
      check wgs.geodesic(wgs.geodesicPoint(a, g.azimuth1, g.distance), b).distance <
        0.001

  test "across the antimeridian, longitudes beyond 180":
    let g = wgs.geodesic(Coord(x: 179, y: 0), Coord(x: -179, y: 0))
    check abs(g.distance - degToRad(2.0) * 6_378_137) < 0.001
    check turned(g.azimuth1, 90) < 1e-9
    let p = wgs.geodesicPoint(Coord(x: 179, y: 0), 90, g.distance)
    check abs(p.x + 179) < 1e-9
    let far = 360.0 * 7e11 # whole turns; to radians and back it is not itself
    check wgs.geodesic(Coord(x: far + 8, y: 0), Coord(x: 8, y: 0)).distance == 0
    check abs(wgs.geodesicPoint(Coord(x: far + 8, y: 0), 0, 0).x - 8) < 1e-12
    check abs(wgs.geodesicPoint(Coord(x: 370, y: 10), 0, 0).x - 10) < 1e-12
    let q = wgs.geodesicPoint(Coord(), far + 8, 1000)
    let r = wgs.geodesicPoint(Coord(), 8, 1000)
    check abs(q.x - r.x) < 1e-12 and abs(q.y - r.y) < 1e-12

  test "a negative distance, and more than the way around":
    let a = Coord(x: 10, y: 20)
    let p = wgs.geodesicPoint(a, 30, -5000)
    let q = wgs.geodesicPoint(a, 210, 5000)
    check abs(p.x - q.x) < 1e-10 and abs(p.y - q.y) < 1e-10
    let around = wgs.geodesicPoint(Coord(), 0, 2 * halfMeridian + 1000)
    let short = wgs.geodesicPoint(Coord(), 0, 1000)
    check abs(around.x - short.x) < 1e-8 and abs(around.y - short.y) < 1e-8

  test "z and t are not read, and come back from geodesicPoint":
    let a = Coord(x: 1, y: 2, z: NaN, t: NaN)
    # Not 0: Apple's compiler joins a multiplication and an addition into one
    # rounding, so the distance of a point to itself can be up to about 2e-10 m.
    check wgs.geodesic(a, a).distance < 1e-9
    let p = wgs.geodesicPoint(Coord(x: 1, y: 2, z: 300, t: 2020.5), 0, 10)
    check p.z == 300 and p.t == 2020.5

  test "a CRS that is not geographic":
    for def in [
      "EPSG:32614", # projected
      "EPSG:4978", # geocentric
      "EPSG:5773", # vertical
      "EPSG:32614+5773", # compound over a projected one
    ]:
      let c = ctx.newCrs(def)
      checkpoint def
      for msg in [c.refusal(Coord(), Coord(x: 1)), c.refusal(Coord(), 0, 1)]:
        check "needs a geographic CRS" in msg
        check "transform the points to a geographic CRS first" in msg
        check "map distance" in msg and "scaleFactors" in msg

  test "a planetocentric CRS and a rotated pole say why":
    # IAU_2015:49902 (Mars Ocentric) has a planetocentric latitude; the rotated
    # pole's angles count on a turned ellipsoid. Neither message names the
    # datum's CRS, which counts longitude west (see the east test above).
    let planetocentric = ctx.newCrs("IAU_2015:49902")
    let rotated = ctx.newCrs(
      "+proj=ob_tran +o_proj=longlat +o_lat_p=30 +o_lon_p=10 +datum=WGS84 +type=crs"
    )
    for msg in [
      planetocentric.refusal(Coord(), Coord(x: 1)),
      planetocentric.refusal(Coord(), 0, 1),
    ]:
      check "needs a geographic CRS" in msg
      check "planetocentric" in msg and "not the geodetic one" in msg
      check "on its datum" notin msg and "map distance" notin msg
    for msg in [rotated.refusal(Coord(), Coord(x: 1)), rotated.refusal(Coord(), 0, 1)]:
      check "needs a geographic CRS" in msg
      check "derived" in msg and "turned ellipsoid" in msg
      check "transform the points to a geographic CRS" in msg
      check "map distance" notin msg

  test "numbers that are none, and latitudes beyond a pole":
    let good = Coord(x: 1, y: 2)
    for bad in [
      Coord(x: NaN, y: 0),
      Coord(x: 0, y: NaN),
      Coord(x: Inf, y: 0),
      Coord(x: -Inf, y: 0),
      Coord(x: 0, y: Inf),
      Coord(x: 0, y: 90.000001),
      Coord(x: 0, y: -91),
    ]:
      checkpoint $bad
      check "latitude" in wgs.refusal(bad, good)
      check "latitude" in wgs.refusal(good, bad)
      check "latitude" in wgs.refusal(bad, 0, 1)
    for bad in [NaN, Inf, -Inf]:
      check "finite azimuth" in wgs.refusal(good, bad, 1)
      check "finite azimuth" in wgs.refusal(good, 0, bad)

  test "another thread is refused":
    var c = wgs
    var f = Foreign(crs: addr c)
    var t: Thread[ptr Foreign]
    createThread(t, useForeign, addr f)
    joinThread(t)
    check f.refused == 2
