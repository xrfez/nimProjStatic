## scaleFactors: the scale and convergence of a projected CRS at a place.
##
## Each check was seen to fail with the code broken: the latitude and finite
## test removed, the projected-CRS test removed, the compound and bound CRS not
## taken apart, the convergence's sign turned, the thread check taken out of
## both `ctxOf` and `pj`; and with proj_factors in place of the measurement (the
## meridian as a number, the spherical methods, the sweep). Of the
## measurement, one at a time: `orient` not called; the place itself not
## checked; the second measurement not held against the first; a pole not
## refused; the method PROJ lacks not told.
##
## Nothing reaches the guard `p.op == nil` of `factorsOf`: PROJ documents the
## nil, but for a method it does not have it gives an operation with an empty
## definition, which the guard after it takes.

import std/[math, options, strutils, typedthreads, unittest]
import nimProjStatic
import nimProjStatic/private/[abi, core]

const parisMeridian = 2.33722917 # degrees east of Greenwich (EPSG:8903)

proc measured(
    ctx: ProjContext, geographic, projected: string, lon, lat, unit, a, rf: float
): tuple[meridional, convergence: float] =
  # Without scaleFactors: a short meridian arc is transformed and its length
  # and direction on the map held against the ellipsoid's (a, 1/f). `unit` is
  # the map's in metres.
  let t = ctx.newTransformer(geographic, projected)
  const d = 1e-4
  let p = t.transform(Coord(x: lon, y: lat - d))
  let q = t.transform(Coord(x: lon, y: lat + d))
  let f = 1 / rf
  let e2 = f * (2 - f)
  let radius = a * (1 - e2) / pow(1 - e2 * sin(degToRad(lat)) ^ 2, 1.5)
  let dx = (q.x - p.x) * unit
  let dy = (q.y - p.y) * unit
  result = (
    meridional: hypot(dx, dy) / (radius * degToRad(2 * d)),
    convergence: -radToDeg(arctan2(dx, dy)),
  )

proc fromGreenwich(c: CtxRef, base: Crs): float =
  # The prime meridian of base, in degrees.
  let pm = proj_get_prime_meridian(c.handle, base.pj)
  var lon, factor: cdouble
  doAssert proj_prime_meridian_get_parameters(c.handle, pm, addr lon, addr factor, nil) !=
    0
  proj_destroy(pm)
  radToDeg(lon * factor)

proc arcs(ctx: ProjContext, crs, base: Crs, lon, lat: float): ScaleFactors =
  # Without scaleFactors and without a projection made for it: arcs of 22 m
  # along the meridian and the parallel, sent through PROJ's own operation
  # from the CRS's own base to the CRS as it stands, with its units, axes and
  # meridian, and held against the ellipsoid. (A Transformer does the same
  # and takes 24 ms to make, 200 times as long.)
  let h = ctx.state.handle
  let op = proj_create_crs_to_crs_from_pj(h, base.pj, crs.pj, nil, nil)
  if op == nil:
    raise newException(ProjOperationError, "no operation")
  let (source, target) = (base.axes, crs.axes)
  # The axes of a polar CRS both point north or south: told by their names.
  let polar = target[0].direction == target[1].direction
  proc at(lon, lat: float): array[2, float] =
    var c: PJ_COORD
    for i in 0 .. 1:
      let angle =
        case source[i].direction
        of "east":
          lon
        of "west":
          -lon
        else:
          lat
      c.v[i] = degToRad(angle) / source[i].unitFactor
    c = proj_trans(op, PJ_FWD, c)
    if abs(c.v[0]) == Inf:
      proj_destroy(op)
      raise newException(ProjTransformError, "no value")
    for i in 0 .. 1:
      let v = c.v[i] * target[i].unitFactor
      if polar:
        result[ord("north" in target[i].name.toLowerAscii)] = v
      else:
        case target[i].direction
        of "east":
          result[0] = v
        of "west":
          result[0] = -v
        of "north":
          result[1] = v
        else:
          result[1] = -v

  const d = 1e-4
  let (n, s) = (at(lon, lat + d), at(lon, lat - d))
  let (e, w) = (at(lon + d, lat), at(lon - d, lat))
  proj_destroy(op)
  let north = [n[0] - s[0], n[1] - s[1]]
  let east = [e[0] - w[0], e[1] - w[1]]
  let ellipsoid = proj_get_ellipsoid(h, base.pj)
  var a, b: cdouble
  discard proj_ellipsoid_get_parameters(h, ellipsoid, addr a, addr b, nil, nil)
  proj_destroy(ellipsoid)
  # The radii of curvature from the two half axes.
  let q = (a * cos(degToRad(lat))) ^ 2 + (b * sin(degToRad(lat))) ^ 2
  let up = (a * b) ^ 2 / pow(q, 1.5) * degToRad(2 * d)
  let across = a ^ 2 / sqrt(q) * cos(degToRad(lat)) * degToRad(2 * d)
  ScaleFactors(
    meridional: hypot(north[0], north[1]) / up,
    parallel: hypot(east[0], east[1]) / across,
    areal: (east[0] * north[1] - east[1] * north[0]) / (up * across),
    convergence: -radToDeg(arctan2(north[0], north[1])),
  )

func agree(f, g: ScaleFactors): bool =
  let turn = abs(f.convergence - g.convergence)
  abs(f.meridional / g.meridional - 1) < 1e-6 and abs(f.parallel / g.parallel - 1) < 1e-6 and
    abs(f.areal / g.areal - 1) < 1e-6 and min(turn, 360 - turn) < 1e-4

proc middle(info: CrsInfo): tuple[lon, lat: float] =
  # Of the area of use, longitude from Greenwich; a little to the side, for a
  # zoned grid is cut at the middle of the world.
  result = (1.0, 1.0)
  if info.area.isSome:
    let a = info.area.get
    let east =
      if a.east < a.west:
        a.east + 360
      else:
        a.east
    result = ((a.west + east) / 2 + 0.01, (a.south + a.north) / 2)

type Foreign = object
  crs: ptr Crs
  refused: bool

proc useForeign(f: ptr Foreign) {.thread.} =
  try:
    discard f.crs[].scaleFactors(-99, 30)
  except ProjThreadError:
    f.refused = true

proc refusal(ctx: ProjContext, def: string, lon, lat: float): string =
  # The message scaleFactors refuses the place with; "" when it gives a value.
  try:
    discard ctx.newCrs(def).scaleFactors(lon, lat)
    result = ""
  except ProjTransformError as e:
    result = e.msg

const
  notSmooth = "the map ends, is cut or is not smooth there"
  nearPole = "nearer to a pole than 0.0029 degrees"

suite "scale factors":
  let ctx = newProjContext()
  let utm = ctx.newCrs("EPSG:32614")

  test "UTM on its central meridian":
    let f = utm.scaleFactors(-99, 30)
    check abs(f.meridional - 0.9996) < 1e-8
    check abs(f.parallel - 0.9996) < 1e-8
    check abs(f.areal - 0.9996 * 0.9996) < 1e-8
    check abs(f.convergence) < 1e-9

  test "PROJ's own test values":
    # PROJ 9.9.0, test/unit/gie_self_tests.cpp, TEST(gie, proj_factors).
    let feet = ctx.newCrs(
      "+proj=tmerc +lat_0=31 +lon_0=-110.166666666667 +k=0.9999 " &
        "+x_0=213360 +y_0=0 +ellps=GRS80 +units=ft +type=crs"
    )
    let f = feet.scaleFactors(-110, 30)
    check abs(f.meridional - 0.99990319) < 1e-8
    check abs(f.parallel - 0.99990319) < 1e-8
    let utm32 = ctx.newCrs("+proj=utm +zone=32 +ellps=GRS80 +type=crs")
    let g = utm32.scaleFactors(9, 0)
    check abs(g.meridional - 0.9996) < 1e-8
    check abs(g.parallel - 0.9996) < 1e-8
    let mercator = ctx.newCrs("EPSG:3395").scaleFactors(12, 55)
    check abs(mercator.convergence) < 1e-9
    check abs(mercator.meridional - mercator.parallel) < 1e-7

  test "the convergence's sign":
    let east = utm.scaleFactors(-97, 30)
    let west = utm.scaleFactors(-101, 30)
    check abs(east.convergence - 1.0003093) < 1e-6
    check abs(west.convergence + 1.0003093) < 1e-6
    let south = ctx.newCrs("EPSG:32714").scaleFactors(-97, -30)
    check abs(south.convergence + 1.0003093) < 1e-6
    # East of the central meridian north of the equator, true north on the map
    # leans west of grid north: grid north is east of true north.
    let m =
      ctx.measured("EPSG:4326", "EPSG:32614", -97, 30, 1, 6378137.0, 298.257223563)
    check m.convergence > 0.99
    check abs(east.convergence - m.convergence) < 1e-5

  test "US survey feet: near 1, as measured":
    let c = ctx.newCrs("EPSG:2277")
    let f = c.scaleFactors(-97.7, 30.3)
    let m = ctx.measured(
      "EPSG:4269", "EPSG:2277", -97.7, 30.3, 1200 / 3937, 6378137.0, 298.257222101
    )
    check abs(f.meridional - 0.999956113) < 1e-8
    check abs(f.meridional - m.meridional) < 1e-8
    check abs(f.convergence - m.convergence) < 1e-6
    check f.convergence > 1.35 # east of the central meridian, 100 20 W

  test "a longitude from Paris, in degrees":
    # EPSG:27572's central meridian is Paris's. EPSG:4275 is the same datum
    # with longitudes from Greenwich.
    let c = ctx.newCrs("EPSG:27572")
    check abs(c.scaleFactors(0, 46.8).convergence) < 1e-9
    let f = c.scaleFactors(3, 47)
    let m = ctx.measured(
      "EPSG:4275", "EPSG:27572", 3 + parisMeridian, 47, 1, 6378249.2, 293.466021293627
    )
    check abs(f.meridional - m.meridional) < 1e-8
    check abs(f.convergence - m.convergence) < 1e-5

  test "a prime meridian that is a number":
    # Each at its central meridian, which counts from the CRS's own: Paris in
    # EPSG:27500, Madrid in EPSG:2062.
    for (def, lon, lat, scale) in [
      ("+proj=tmerc +lon_0=0 +ellps=GRS80 +pm=-3.687375 +type=crs", 0.0, 45.0, 1.0),
      ("EPSG:27500", 5.4, 49.5, 0.99950908),
      ("EPSG:2062", 0.0, 40.0, 0.9988085293),
    ]:
      let f = ctx.newCrs(def).scaleFactors(lon, lat)
      check abs(f.meridional - scale) < 1e-8
      check abs(f.parallel - scale) < 1e-8
      check abs(f.convergence) < 1e-8
    # The middle of their areas: grid north is n * (lon - lon_0) from true north
    # in a Lambert conformal, n = sin(lat_0). 2.33722917 and -3.687375 degrees
    # are the meridians.
    let nord = ctx.newCrs("EPSG:27500").scaleFactors(5.2, 49.5)
    check abs(nord.convergence - sin(degToRad(49.5)) * (5.2 - 5.4)) < 1e-6
    let spain = ctx.newCrs("EPSG:2062").scaleFactors(0.7, 40)
    check abs(spain.convergence - sin(degToRad(40.0)) * 0.7) < 1e-6

  test "a spherical method: distances on the ellipsoid":
    # Measured by transformed arcs over the ellipsoid.
    let ease = ctx.newCrs("EPSG:3975").scaleFactors(0, 0.3)
    check abs(ease.meridional - 1.16117) < 1e-5
    check abs(ease.areal - 1.00449) < 1e-5
    let atlas = ctx.newCrs("EPSG:9311").scaleFactors(-129, 45.1)
    check abs(atlas.areal - 0.99773) < 1e-5
    # A CRS on a sphere has no other surface: 1 / cos(lat) in a Mercator.
    let sphere = ctx.newCrs("+proj=merc +R=6371000 +type=crs").scaleFactors(20, 60)
    check abs(sphere.meridional - 2) < 1e-8
    check abs(sphere.parallel - 2) < 1e-8
    # PROJ rounds most where this one crosses the equator.
    let moon = ctx.newCrs("+proj=tmerc +R=1737400 +type=crs").scaleFactors(0.01, 0)
    check abs(moon.meridional - 1) < 2e-6

  test "a south- or west-oriented method: as with x east and y north":
    let south = ctx.newCrs("EPSG:2049").scaleFactors(22, -30)
    let north =
      ctx.newCrs("+proj=tmerc +lon_0=21 +ellps=WGS84 +type=crs").scaleFactors(22, -30)
    check south == north
    check south.convergence < -0.49
    check south.areal > 0
    # Krovak counted from Ferro, 17 40 W of Greenwich, and from Greenwich.
    let ferro = ctx.newCrs("EPSG:2065").scaleFactors(15 + 17 + 40 / 60, 50)
    let greenwich = ctx.newCrs("EPSG:5514").scaleFactors(15, 50)
    check abs(ferro.meridional - greenwich.meridional) < 1e-8
    check abs(ferro.areal - greenwich.areal) < 1e-8
    check abs(ferro.convergence - greenwich.convergence) < 1e-6

  test "where the map is cut, 180 degrees from the central meridian: refused":
    for def in ["EPSG:3857", "EPSG:3395"]:
      let c = ctx.newCrs(def)
      for lon in [180.0, -180.0, 179.9999, -179.9999, 540.0]:
        check notSmooth in ctx.refusal(def, lon, 10)
      # 1.1 km from the cut the map is whole, and a Mercator's scale is the
      # same on every meridian.
      let (f, want) = (c.scaleFactors(179.99, 10), c.scaleFactors(0, 10))
      check abs(f.parallel - want.parallel) < 1e-9
      check abs(f.areal - want.areal) < 1e-9
    # The edge of a zone in a grid of zones.
    check notSmooth in ctx.refusal("EPSG:32600", 6, 30)
    check abs(ctx.newCrs("EPSG:32600").scaleFactors(3, 30).meridional - 0.9996) < 1e-8

  test "a join of PROJ's table, and a map that is not smooth: refused":
    # PROJ joins Robinson's table every 5 degrees of latitude with a jump of
    # about 1.5 m: one measurement across it gave 0.97759449 at (10, 30).
    for lat in [30.0, 30.001, 45.0, 5.0, -30.0]:
      check notSmooth in ctx.refusal("ESRI:54030", 10, lat)
    let robinson = ctx.newCrs("ESRI:54030").scaleFactors(10, 30.002)
    check abs(robinson.meridional - 0.965389) < 1e-6
    # Van der Grinten around its equator, where one measurement gave 1.361175.
    check notSmooth in ctx.refusal("ESRI:54029", 0.05, 0.03)
    check notSmooth in ctx.refusal("ESRI:54029", 10, 0.001)
    # A Mercator's scale changes too fast above 89.4 degrees.
    check notSmooth in ctx.refusal("EPSG:3395", 12, 89.9)
    let mercator = ctx.newCrs("EPSG:3395").scaleFactors(12, 89)
    check abs(mercator.parallel / 57.1066355 - 1) < 1e-6
    check abs(mercator.meridional / 57.1066355 - 1) < 1e-6

  test "nearer to a pole than 320 m: refused":
    for (def, lon) in [
      ("EPSG:6931", 0.0),
      ("EPSG:32661", 30.0),
      ("EPSG:32614", -99.0),
      ("EPSG:3031", 30.0),
      ("EPSG:3395", 3.0),
      ("EPSG:2154", 3.0),
      ("ESRI:54030", 3.0),
    ]:
      for lat in [90.0, -90.0, 89.9999, 89.999, -89.9975]:
        check nearPole in ctx.refusal(def, lon, lat)
    # The equal-area EPSG:6931 has its origin at the pole, the
    # scale 1 there: a step that shrinks toward the pole gave 1.01367769.
    let ease = ctx.newCrs("EPSG:6931").scaleFactors(0, 89.99)
    check abs(ease.meridional - 1) < 1e-6
    check abs(ease.parallel - 1) < 1e-6
    # 335 m from the pole.
    let south = ctx.newCrs("EPSG:3031").scaleFactors(30, -89.997)
    check abs(south.meridional - 0.972769) < 1e-6
    check abs(south.parallel - 0.972769) < 1e-6
    check abs(south.convergence + 30) < 1e-4
    # EPSG:32661 has the scale 0.994 at the pole; grid north there is the
    # meridian 0.
    let polar = ctx.newCrs("EPSG:32661").scaleFactors(30, 89.997)
    check abs(polar.meridional - 0.994) < 1e-6
    check abs(polar.parallel - 0.994) < 1e-6
    check abs(polar.convergence - 30) < 1e-4
    # Far from the origin of the map's x and y, where rounding shows most.
    for lon in [-99.0, -60.0, -54.0, 10.0]:
      for lat in [-89.997, 89.997]:
        let f = utm.scaleFactors(lon, lat)
        check abs(f.meridional - 0.9996) < 1e-6
        check abs(f.parallel - 0.9996) < 1e-6

  test "a projection method PROJ does not have":
    for def in ["EPSG:22300", "EPSG:2963"]:
      try:
        discard ctx.newCrs(def).scaleFactors(0, 35)
        check false
      except ProjTransformError as e:
        check "PROJ cannot compute its projection method" in e.msg

  test "the axis order makes no difference":
    for (northFirst, eastFirst) in [
      ("EPSG:31467", "EPSG:5683"), ("EPSG:5513", "EPSG:5514")
    ]:
      let a = ctx.newCrs(northFirst)
      let b = ctx.newCrs(eastFirst)
      check a.axes[0].direction != b.axes[0].direction
      check a.scaleFactors(11, 50) == b.scaleFactors(11, 50)

  test "a compound CRS and a bound one: the horizontal part":
    let plain = ctx.newCrs("EPSG:2277").scaleFactors(-100, 30)
    check ctx.newCrs("EPSG:2277+5703").scaleFactors(-100, 30) == plain
    let bound = ctx.newCrs("+proj=utm +zone=14 +ellps=GRS80 +towgs84=0,0,0 +type=crs")
    let grs = ctx.newCrs("+proj=utm +zone=14 +ellps=GRS80 +type=crs")
    let want = grs.scaleFactors(-97, 30)
    let got = bound.scaleFactors(-97, 30)
    check abs(got.meridional - want.meridional) < 1e-9
    check abs(got.convergence - want.convergence) < 1e-9
    # A compound CRS over a bound one.
    let both = ctx.newCrs(
      "+proj=utm +zone=14 +ellps=GRS80 +towgs84=0,0,0 +geoidgrids=@null " & "+type=crs"
    )
    check abs(both.scaleFactors(-97, 30).meridional - want.meridional) < 1e-9

  test "only a projected CRS":
    for def in [
      "EPSG:4326", "EPSG:4978", "EPSG:5703", "EPSG:4326+5703",
      "+proj=longlat +ellps=GRS80 +towgs84=0,0,0 +type=crs",
    ]:
      expect ValueError:
        discard ctx.newCrs(def).scaleFactors(0, 0)
    try:
      discard ctx.newCrs("EPSG:4326").scaleFactors(0, 0)
    except ValueError as e:
      check "needs a projected CRS" in e.msg
      check "such as a UTM zone" in e.msg

  test "inputs refused":
    for (lon, lat) in [
      (NaN, 30.0),
      (-99.0, NaN),
      (Inf, 30.0),
      (-Inf, 30.0),
      (-99.0, Inf),
      (-99.0, 90.001),
      (-99.0, -90.001),
    ]:
      expect ValueError:
        discard utm.scaleFactors(lon, lat)
    # A pole is a place, but one without a value.
    for lat in [90.0, -90.0]:
      expect ProjTransformError:
        discard utm.scaleFactors(-99, lat)

  test "no value: an error, not zeros":
    for (lon, lat) in [(-9.0, 0.0), (81.0, 0.0), (621.0, 30.0)]:
      expect ProjTransformError:
        discard utm.scaleFactors(lon, lat)
    # PROJ's own reason and error number where the place itself has no value.
    try:
      discard utm.scaleFactors(621, 30)
      check false
    except ProjTransformError as e:
      check e.code != 0
      check "latitude 30.0: utm: Invalid longitude" in e.msg
    # On the equator the map is cut 180 degrees from the central meridian: the
    # north side is at its top, the south side at its bottom. The place has a
    # value, a place beside it has none.
    check ctx.refusal("EPSG:32614", 81, 0).endsWith(notSmooth)
    check utm.scaleFactors(81, 30).convergence == 180
    # The last place that has a value: none east of it, so no scale.
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var inside = -20.0
    var beyond = -9.0
    while beyond - inside > 1e-9:
      let mid = (inside + beyond) / 2
      try:
        discard t.transform(Coord(x: mid, y: 0))
        inside = mid
      except ProjTransformError:
        beyond = mid
    expect ProjTransformError:
      discard utm.scaleFactors(inside, 0)
    # 100 m before it the shorter measurement has all its places, the longer
    # one has not.
    check ctx.refusal("EPSG:32614", inside - 0.0009, 0).endsWith(notSmooth)
    check utm.scaleFactors(-99, 30).meridional < 1

  test "the middle of every projected EPSG CRS":
    var compared, refused = 0
    for info in ctx.crsCatalog({ckProjected}, deprecated = true):
      let c = ctx.newCrs(info.id)
      let base = toCrs(ctx.state, proj_crs_get_geodetic_crs(ctx.state.handle, c.pj))
      let place = info.middle
      let lon = place.lon - ctx.state.fromGreenwich(base)
      var f, g: ScaleFactors
      var fails, arcsFail = false
      try:
        f = c.scaleFactors(lon, place.lat)
      except ProjTransformError:
        fails = true
      try:
        g = ctx.arcs(c, base, lon, place.lat)
      except ProjError:
        arcsFail = true
      if fails and arcsFail:
        inc refused
      elif not fails and not arcsFail and agree(f, g):
        inc compared
      else:
        checkpoint info.id & " " & info.projectionMethod & " " & $f & " " & $g
        fail()
    check compared > 5700
    check refused < 40

  test "another thread is refused":
    var c = utm
    var f = Foreign(crs: addr c)
    var t: Thread[ptr Foreign]
    createThread(t, useForeign, addr f)
    joinThread(t)
    check f.refused
