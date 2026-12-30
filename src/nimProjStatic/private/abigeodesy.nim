# Raw binding of the part of PROJ's C API (proj.h) that measures on a map (a
# projected CRS put together from its parts) and of geodesic.h, which measures
# on the ellipsoid (geodesics and rings). Names follow proj.h and geodesic.h.
# The native build installs both headers.
# Private, like abi.nim, which links PROJ.

import ./abi

type PJ_CARTESIAN_CS_2D_TYPE* {.importc, header: "proj.h".} = cint

var PJ_CART2D_EASTING_NORTHING* {.importc, header: "proj.h", nodecl.}:
  PJ_CARTESIAN_CS_2D_TYPE

proc proj_create_cartesian_2D_cs*(
  ctx: ptr PJ_CONTEXT,
  kind: PJ_CARTESIAN_CS_2D_TYPE,
  unitName: cstring,
  unitConvFactor: cdouble,
): ptr PJ {.importc, cdecl, header: "proj.h".}

proc proj_create_projected_crs*(
  ctx: ptr PJ_CONTEXT,
  crsName: cstring,
  geodeticCrs, conversion, coordinateSystem: ptr PJ,
): ptr PJ {.importc, cdecl, header: "proj.h".}

proc proj_is_derived_crs*(
  ctx: ptr PJ_CONTEXT, crs: ptr PJ
): cint {.importc, cdecl, header: "proj.h".}

# The ellipsoid is that of the CRS `p`; its axis order, unit and prime meridian
# are not used. Longitude (v[0]) and latitude (v[1]) go in and come out in
# radians. proj_geod gives metres, then the two azimuths in DEGREES, both
# forward; proj_geod_direct takes and gives its azimuths in radians.
proc proj_geod*(
  p: ptr PJ, a, b: PJ_COORD
): PJ_COORD {.importc, cdecl, header: "proj.h".}

proc proj_geod_direct*(
  p: ptr PJ, a: PJ_COORD, azimuth, distance: cdouble
): PJ_COORD {.importc, cdecl, header: "proj.h".}

type
  GeodGeodesic* {.importc: "struct geod_geodesic", header: "geodesic.h".} = object
    a, f, f1, e2, ep2, n, b, c2, etol2: cdouble
    A3x: array[6, cdouble]
    C3x: array[15, cdouble]
    C4x: array[21, cdouble]

  GeodPolygon* {.importc: "struct geod_polygon", header: "geodesic.h".} = object
    lat, lon, lat0, lon0: cdouble
    areaSum {.importc: "A".}, perimeterSum {.importc: "P".}: array[2, cdouble]
    polyline, crossings: cint
    num: cuint

{.push importc, cdecl, header: "geodesic.h".}

proc geod_init*(g: ptr GeodGeodesic, a, f: cdouble)
proc geod_polygon_init*(p: ptr GeodPolygon, polylinep: cint)
proc geod_polygon_addpoint*(g: ptr GeodGeodesic, p: ptr GeodPolygon, lat, lon: cdouble)
proc geod_polygon_compute*(
  g: ptr GeodGeodesic,
  p: ptr GeodPolygon,
  reverse, sign: cint,
  area, perimeter: ptr cdouble,
): cuint

{.pop.}
