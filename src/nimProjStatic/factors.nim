## Distance on the map to distance on the ground: the scale and the meridian
## convergence of a projected CRS at a place.

import std/[math, strutils]
import private/[abi, abigeodesy, core]
import errors, crs

type ScaleFactors* = object ## A projected CRS's map at one place.
  meridional*: float ## scale along the meridian, 1.0 = true scale
  parallel*: float ## scale along the parallel, 1.0 = true scale
  areal*: float ## scale of areas, 1.0 = true scale
  convergence*: float
    ## degrees, grid north from true north, positive when grid north is east of
    ## (clockwise from) true north

const
  # Radians between the places compared, 64 m on the Earth, and twice that for
  # the second measurement: less shows PROJ's rounding (a spherical transverse
  # Mercator at the equator).
  step = 1e-5
  nearPole = 5e-5 # nearer to a pole than this, 320 m, nothing is measured
  limit = 1e-6 # the two measurements may differ by this, and no more

type
  Reading = tuple[index: int, sign: float] # where a coordinate of PROJ's stands

  Projection = object
    # The projection of a projected CRS and nothing else: longitude (from the
    # CRS's own meridian) and latitude in radians to metres on the map.
    op: ptr PJ
    a, e2: float # the CRS's ellipsoid: semi-major metres, eccentricity squared
    east, north: Reading

  Vec = array[2, float] # metres east, north

func `-`(p, q: Vec): Vec =
  [p[0] - q[0], p[1] - q[1]]

func finite(v: Vec): bool =
  abs(v[0]) < Inf and abs(v[1]) < Inf

proc projectionOf(ctx: CtxRef, pj: ptr PJ): Projection =
  # The projection of pj, a projected CRS, over a base made for it: pj's
  # ellipsoid with the prime meridian 0. The projection counts longitude from
  # pj's own meridian, so nothing is left to shift; and proj_factors is not
  # used, which shifts when that meridian is a number and measures a spherical
  # method against its sphere. Each call takes the nil of a failed one before.
  let h = ctx.handle
  let ellipsoid = proj_get_ellipsoid(h, pj)
  var a, b, rf: cdouble
  discard proj_ellipsoid_get_parameters(h, ellipsoid, addr a, addr b, nil, addr rf)
  let lonLat =
    proj_create_ellipsoidal_2D_cs(h, PJ_ELLPS2D_LONGITUDE_LATITUDE, "Radian", 1)
  let base = proj_create_geographic_crs(
    h,
    "longitude, latitude",
    "unnamed datum",
    proj_get_name(ellipsoid),
    a,
    rf,
    "Reference prime meridian",
    0,
    nil,
    0,
    lonLat,
  )
  let conversion = proj_crs_get_coordoperation(h, pj)
  let metres = proj_create_cartesian_2D_cs(h, PJ_CART2D_EASTING_NORTHING, "metre", 1)
  let map = proj_create_projected_crs(h, nil, base, conversion, metres)
  result = Projection(
    op: proj_crs_get_coordoperation(h, map),
    a: a,
    e2: 1 - (b / a) ^ 2,
    east: (0, 1.0),
    north: (1, 1.0),
  )
  for part in [map, metres, conversion, base, lonLat, ellipsoid]:
    proj_destroy(part)

proc orient(p: var Projection, definition: string) =
  # A south- or west-oriented method gives its own order and directions
  # whatever the axes asked for, and says so: +axis=wsu, west then south.
  const key = "axis="
  let at = definition.find(key)
  if at >= 0:
    for i in 0 .. 1:
      case definition[at + key.len + i]
      of 'e':
        p.east = (i, 1.0)
      of 'w':
        p.east = (i, -1.0)
      of 'n':
        p.north = (i, 1.0)
      of 's':
        p.north = (i, -1.0)
      else:
        discard

proc place(p: Projection, lam, phi: float): Vec =
  # Not finite where the projection has no value.
  var c: PJ_COORD
  c.v = [lam, phi, 0.0, 0.0]
  c = proj_trans(p.op, PJ_FWD, c)
  [p.east.sign * c.v[p.east.index], p.north.sign * c.v[p.north.index]]

proc measure(p: Projection, lam, phi, d: float): ScaleFactors =
  # The map's steps over the ellipsoid's, whose radii of curvature are m along
  # the meridian and n across it: central differences, `d` radians to each
  # side. Not finite where a step has no value.
  let w = sqrt(1 - p.e2 * sin(phi) ^ 2)
  let m = p.a * (1 - p.e2) / w ^ 3
  let n = p.a / w
  # Toward a pole the step of longitude stops growing, for both lengths alike.
  let dLam = min(d / cos(phi), 1e-3)
  let north = p.place(lam, phi + d) - p.place(lam, phi - d)
  let east = p.place(lam + dLam, phi) - p.place(lam - dLam, phi)
  let up = 2 * m * d
  let across = 2 * n * cos(phi) * dLam
  result = ScaleFactors(
    meridional: hypot(north[0], north[1]) / up,
    parallel: hypot(east[0], east[1]) / across,
    areal: (east[0] * north[1] - north[0] * east[1]) / (up * across),
    convergence: radToDeg(arctan2(0.0 - north[0], north[1])), # 0.0 -: never -0.0
  )

func near(x, y: float): bool =
  # Within `limit` of each other, by their size. False when one is not finite.
  abs(x - y) <= limit * min(abs(x), abs(y))

func agree(f, g: ScaleFactors): bool =
  # Every value within `limit`, the convergence in radians. All four are
  # compared, though no test fails without any one of them: a break in the map
  # can stretch a step without turning it, turn it without stretching it, or
  # shear without changing a length, and then fewer of the values tell.
  near(f.meridional, g.meridional) and near(f.parallel, g.parallel) and
    near(f.areal, g.areal) and abs(f.convergence - g.convergence) <= radToDeg(limit)

proc refusal(ctx: CtxRef, msg: string): ref ProjTransformError =
  # For what this module finds itself; what PROJ logged meanwhile is not the
  # reason.
  ctx.clearLog()
  (ref ProjTransformError)(msg: msg)

proc noFactors(c: Crs, lon, lat: float): string =
  # The start of the message where there is no value.
  "no scale factors in '" & $c & "' at longitude " & $lon & ", latitude " & $lat

proc factorsAt(ctx: CtxRef, p: Projection, c: Crs, lon, lat: float): ScaleFactors =
  # One measurement cannot tell that it is wrong, so there are two, of two
  # lengths: where the map is smooth they agree.
  let lam = degToRad(lon)
  let phi = degToRad(lat)
  if abs(phi) > PI / 2 - nearPole:
    raise ctx.refusal(
      noFactors(c, lon, lat) &
        ": nearer to a pole than 0.0029 degrees (320 m on the Earth) nothing is measured"
    )
  elif not p.place(lam, phi).finite:
    raise failure(ProjTransformError, noFactors(c, lon, lat), ctx, proj_errno(p.op))
  else:
    result = p.measure(lam, phi, step)
    if not agree(result, p.measure(lam, phi, 2 * step)):
      raise ctx.refusal(
        noFactors(c, lon, lat) & ": the map ends, is cut or is not smooth there"
      )

proc factorsOf(ctx: CtxRef, pj: ptr PJ, c: Crs, lon, lat: float): ScaleFactors =
  # pj is c or the part of c looked at so far.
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
      result = factorsOf(ctx, part, c, lon, lat)
    finally:
      proj_destroy(part)
  elif kind != PJ_TYPE_PROJECTED_CRS:
    raise newException(
      ValueError,
      "scaleFactors needs a projected CRS, and '" & $c &
        "' is not one: pass the CRS the map's x and y are in, such as a UTM zone",
    )
  else:
    var p = projectionOf(ctx, pj)
    if p.op == nil:
      raise failure(
        ProjTransformError,
        "no scale factors in '" & $c & "'",
        ctx,
        proj_context_errno(ctx.handle),
      )
    try:
      let definition = $proj_pj_info(p.op).definition
      if definition.len == 0:
        raise ctx.refusal(
          "no scale factors in '" & $c & "': PROJ cannot compute its projection method"
        )
      p.orient(definition)
      result = factorsAt(ctx, p, c, lon, lat)
    finally:
      proj_destroy(p.op)

proc scaleFactors*(c: Crs, lon, lat: float): ScaleFactors =
  ## The scale and the meridian convergence of the projected CRS `c` at a
  ## place (a compound CRS: of its horizontal part).
  ##
  ## `lon` and `lat` are degrees on the CRS's own datum, east and north
  ## positive, longitude first whatever the CRS's axis order. `lat` is the
  ## geodetic (planetographic) latitude, also for a CRS of another planet
  ## whose base counts a planetocentric one. The longitude counts from the
  ## CRS's own prime meridian, which is not always Greenwich: in EPSG:27572
  ## (and every CRS on NTF (Paris)) 0 is the meridian of Paris, 2.33722917
  ## degrees east of Greenwich, and although the CRS states that meridian in
  ## grads, `lon` and `lat` here are degrees.
  ##
  ## A scale factor is map distance over distance on the ellipsoid; height is
  ## not in it. The CRS's unit is not in it either: in a CRS in US survey
  ## feet (EPSG:2277) a factor is near 1, both distances in one unit. For a
  ## conformal projection (UTM, Lambert conformal) `meridional` and
  ## `parallel` are equal.
  ##
  ## The convergence is the direction of grid north (+y of a map with x east
  ## and y north) clockwise from true north, so that true azimuth = grid
  ## azimuth + convergence: in UTM north of the equator it is positive east of
  ## the central meridian (+1.0 degree at 97 W, 30 N in EPSG:32614, central
  ## meridian 99 W) and negative west of it. A south- or west-oriented CRS is
  ## measured as the same projection with x east and y north.
  ##
  ## The distance on the ellipsoid is always on the CRS's own, also where the
  ## projection's formulas are those of a sphere: the equal-area EPSG:3975 has
  ## an `areal` of 1.0045 at the equator, for that sphere is not the ellipsoid.
  ##
  ## Outside the CRS's area of use the values are right but the scale can be
  ## far from 1.
  ##
  ## The values are measured twice, from places 64 m to each side and from
  ## places 128 m to each side (on the Earth), and given only where the two
  ## agree within 1e-6. So there is no value, but a `ProjTransformError`,
  ## within 128 m of a place where the map ends, is cut or is not smooth: 180
  ## degrees from the central meridian of a Mercator (EPSG:3857 at longitude
  ## 180; 179.99 has a value), 90 degrees from it on the equator in a
  ## transverse Mercator, on the edge of a zone in a grid of zones
  ## (EPSG:32600), on the joins of a projection that PROJ computes from a table
  ## (Robinson, ESRI:54030: every 5 degrees of latitude but the equator), and
  ## where the scale changes too fast (a Mercator above 89.4 degrees). Nor is
  ## there a value nearer to a pole than 0.0029 degrees (320 m on the Earth),
  ## in any projection.
  ##
  ## Every call takes the CRS apart anew, which takes much longer than a
  ## transformed point: for a dense grid of places, measure at some and
  ## interpolate.
  ##
  ## Raises `ValueError` when `c` is not a projected CRS (a derived projected
  ## CRS, such as a site grid laid over a UTM zone, is not measured), when
  ## `lon` or `lat` is NaN or infinite, and when `lat` is beyond 90 or -90;
  ## `ProjTransformError` where the projection has no value (a longitude
  ## beyond 10 radians, 573 degrees, is one), where the two measurements
  ## differ, near a pole, and everywhere in a CRS whose projection method PROJ
  ## does not have (EPSG:22300).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let f = ctx.newCrs("EPSG:32614").scaleFactors(-99, 30) # central meridian
    doAssert abs(f.meridional - 0.9996) < 1e-6 and abs(f.convergence) < 1e-6
  let ctx = c.ctxOf
  # NaN fails both comparisons. For an infinite longitude PROJ would return
  # zeros and no error number.
  if not (abs(lat) <= 90 and abs(lon) < Inf):
    raise newException(
      ValueError,
      "scaleFactors needs a finite longitude and a latitude from -90 to 90 in " &
        "degrees, not longitude " & $lon & ", latitude " & $lat,
    )
  ctx.clearLog()
  result = factorsOf(ctx, c.pj, c, lon, lat)
  ctx.clearLog()
