## Distance, direction and area on the ellipsoid of a geographic CRS.

import std/math
import private/[abi, abigeodesy, core]
import errors, crs, transform

type Geodesic* = object ## The geodesic from a first point to a second.
  distance*: float ## metres on the ellipsoid
  azimuth1*: float
    ## degrees clockwise from true north at the first point, the direction of
    ## travel there, from -180 to 180
  azimuth2*: float
    ## the same at the second point, still the direction of travel: the way
    ## back from it is `azimuth2 + 180`

type GeodesicArea* = object ## The geodesic area and perimeter of a ring.
  area*: float ## square metres on the ellipsoid
  perimeter*: float ## metres on the ellipsoid

proc checkGeographic(ctx: CtxRef, pj: ptr PJ, c: Crs, what: string) =
  # pj is c or the part of c looked at so far. The geodesic functions need no
  # part taken out: PROJ gives a CRS the ellipsoid of the geodetic CRS in it.
  let kind = proj_get_type(pj)
  if kind == PJ_TYPE_COMPOUND_CRS or kind == PJ_TYPE_BOUND_CRS:
    let part =
      if kind == PJ_TYPE_COMPOUND_CRS:
        proj_crs_get_sub_crs(ctx.handle, pj, 0)
      else:
        proj_get_source_crs(ctx.handle, pj)
    if part == nil:
      raise failure(
        ProjError,
        "cannot take '" & c.name & "' apart",
        ctx,
        proj_context_errno(ctx.handle),
      )
    try:
      checkGeographic(ctx, part, c, what)
    finally:
      proj_destroy(part)
  elif (kind != PJ_TYPE_GEOGRAPHIC_2D_CRS and kind != PJ_TYPE_GEOGRAPHIC_3D_CRS) or
      proj_is_derived_crs(ctx.handle, pj) != 0:
    let geographic =
      kind == PJ_TYPE_GEOGRAPHIC_2D_CRS or kind == PJ_TYPE_GEOGRAPHIC_3D_CRS
    let why =
      if kind == PJ_TYPE_GEODETIC_CRS:
        # A spherical coordinate system with planetocentric latitude.
        "its latitude is planetocentric, not the geodetic one: transform the " &
          "points to a geographic CRS with a geodetic latitude first"
      elif geographic:
        # Only a derived one gets here: a rotated pole counts its angles on a
        # turned ellipsoid, where the ellipsoid's distances are not those.
        "it is derived, and its angles may count on a turned ellipsoid (a rotated pole): " &
          "transform the points to a geographic CRS that is not derived first"
      else:
        "transform the points to a geographic CRS first, such as the one on its " &
          "datum (a distance from x and y is a map distance: see scaleFactors)"
    raise newException(
      ValueError, what & " needs a geographic CRS, and '" & $c & "' is not one: " & why
    )

proc checkPoint(p: Coord, what: string) =
  # NaN fails both comparisons.
  if not (abs(p.y) <= 90 and abs(p.x) < Inf):
    raise newException(
      ValueError,
      what & " needs a finite longitude and a latitude from -90 to 90 in degrees, " &
        "not longitude " & $p.x & ", latitude " & $p.y,
    )

func radians(p: Coord): PJ_COORD =
  # The remainder is exact: a large longitude loses nothing on the way.
  result.v = [degToRad(p.x mod 360.0), degToRad(p.y), 0.0, 0.0]

proc geodesic*(c: Crs, a, b: Coord): Geodesic =
  ## The distance from `a` to `b` on the ellipsoid of the geographic CRS `c`
  ## (a compound CRS: of its horizontal part), and the direction of the
  ## geodesic at both ends.
  ##
  ## `x` is the longitude and `y` the latitude, in degrees, on the CRS's own
  ## datum and from its own prime meridian, longitude first whatever the CRS's
  ## axis order (also where the CRS states grads). `x` is east positive and `y`
  ## north positive, also where the CRS counts longitude west: then `x` runs
  ## east, the opposite way to the value the CRS states. `z` and `t` are not
  ## read. Any finite longitude is taken, and the line may cross the antimeridian.
  ##
  ## The distance is on the ellipsoid, not at the height of the points, and it
  ## is not the distance on a map (`scaleFactors` relates the two).
  ##
  ## From a point to itself the distance is 0 apart from rounding (a joined
  ## multiplication and addition can leave less than 1e-9 m), and both azimuths are
  ## 180, or 0 south of the equator (at a pole given with two longitudes, other
  ## values): none says anything about a direction. Between opposite points (and
  ## nearly opposite ones on the equator) there are several shortest lines: the
  ## distance is right, and the azimuths are those of one of them. At a pole an
  ## azimuth counts from the meridian of the longitude given there.
  ##
  ## Raises `ValueError` when `c` is not a geographic CRS: a projected,
  ## geocentric, vertical, planetocentric or derived CRS. A derived CRS such
  ## as a rotated pole may count angles on a turned ellipsoid. Also raises
  ## when a longitude or latitude is NaN or infinite, or latitude is outside
  ## -90 to 90.
  ##
  ## After transforming from a planetocentric CRS to a geographic CRS with
  ## geodetic latitude, put the output in longitude, latitude order, in degrees
  ## with east and north positive. For example, a transformer made with
  ## `allowOtherAxes` can give latitude first and longitude positive west.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let g = ctx.newCrs("EPSG:4326").geodesic(Coord(x: 2, y: 49), Coord(x: 2, y: 50))
    doAssert abs(g.distance - 111_219.409) < 0.001 and g.azimuth1 == 0
  let ctx = c.ctxOf
  checkPoint(a, "geodesic")
  checkPoint(b, "geodesic")
  ctx.clearLog()
  checkGeographic(ctx, c.pj, c, "geodesic")
  let r = proj_geod(c.pj, a.radians, b.radians)
  ctx.clearLog()
  result = Geodesic(distance: r.v[0], azimuth1: r.v[1], azimuth2: r.v[2])

proc geodesicPoint*(c: Crs, a: Coord, azimuth, distance: float): Coord =
  ## The point `distance` metres from `a` along the geodesic that leaves `a` at
  ## `azimuth`, degrees clockwise from true north, on the ellipsoid of the
  ## geographic CRS `c` (a compound CRS: of its horizontal part).
  ##
  ## `a` and the result are longitude `x` and latitude `y` in degrees, as in
  ## `geodesic`. The result's longitude is from -180 to 180, and its `z` and
  ## `t` are those of `a`. A negative distance goes the opposite way. A
  ## distance longer than the way around goes around; its rounding is about
  ## 1e-16 of it. At a pole the azimuth counts from the meridian of `a.x`.
  ##
  ## Raises `ValueError` when `c` is not a geographic CRS, as `geodesic`; when
  ## a number is NaN or infinite; and when `a.y` is beyond 90 or -90.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let p = ctx.newCrs("EPSG:4326").geodesicPoint(Coord(x: 2, y: 49), 0, 111_219.409)
    doAssert abs(p.x - 2) < 1e-9 and abs(p.y - 50) < 1e-8
  let ctx = c.ctxOf
  checkPoint(a, "geodesicPoint")
  if not (abs(azimuth) < Inf and abs(distance) < Inf):
    raise newException(
      ValueError,
      "geodesicPoint needs a finite azimuth and distance, not azimuth " & $azimuth &
        ", distance " & $distance,
    )
  ctx.clearLog()
  checkGeographic(ctx, c.pj, c, "geodesicPoint")
  let r = proj_geod_direct(c.pj, a.radians, degToRad(azimuth mod 360.0), distance)
  ctx.clearLog()
  result = Coord(x: radToDeg(r.v[0]), y: radToDeg(r.v[1]), z: a.z, t: a.t)

proc geodesicArea*(c: Crs, lon, lat: openArray[float]): GeodesicArea =
  ## Measures a ring on the ellipsoid of the geographic CRS `c` (a compound
  ## CRS uses its horizontal part). Edges follow the shortest geodesics.
  ## Give longitude east and latitude north in degrees, as in `geodesic`.
  ## The ring closes automatically. A repeated closing vertex is optional; it
  ## has the same numbers as the first vertex (0 and 360 are two vertices).
  ##
  ## Area is nonnegative in either direction so the same boundary gives the
  ## same measurement. For a simple ring the smaller region is measured,
  ## including a polar cap if it is the smaller region. If the intended
  ## region covers more than half the ellipsoid, the area is its complement.
  ## Loops of a self-intersecting ring contribute with their winding signs
  ## before the absolute value is taken.
  ##
  ## Raises `ValueError` for different array lengths, fewer than three
  ## vertices excluding the optional closing vertex, or an invalid CRS or
  ## coordinate as in `geodesic`.
  let ctx = c.ctxOf
  if lon.len != lat.len:
    raise newException(
      ValueError, "geodesicArea needs longitude and latitude arrays of equal length"
    )
  var count = lon.len
  if count > 1 and lon[0] == lon[count - 1] and lat[0] == lat[count - 1]:
    dec count
  if count < 3:
    raise newException(ValueError, "geodesicArea needs at least three ring vertices")

  ctx.clearLog()
  checkGeographic(ctx, c.pj, c, "geodesicArea")
  let ellipsoid = c.ellipsoid
  let rf = ellipsoid.inverseFlattening
  let flattening =
    if rf == 0:
      0.0
    else:
      1.0 / rf
  var g: GeodGeodesic
  var p: GeodPolygon
  geod_init(addr g, ellipsoid.semiMajor, flattening)
  geod_polygon_init(addr p, 0)
  for i in 0 ..< count:
    checkPoint(Coord(x: lon[i], y: lat[i]), "geodesicArea")
    geod_polygon_addpoint(addr g, addr p, lat[i], lon[i])
  discard
    geod_polygon_compute(addr g, addr p, 0, 1, addr result.area, addr result.perimeter)
  result.area = abs(result.area)
