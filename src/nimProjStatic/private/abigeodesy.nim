# Raw binding of the part of PROJ's C API (proj.h) that measures on a map (a
# projected CRS put together from its parts) and on the ellipsoid (the
# geodesic functions; geodesic.h is not installed). Names follow proj.h. Not part of
# the public API, as abi.nim, which links PROJ.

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

proc proj_crs_get_coordoperation*(
  ctx: ptr PJ_CONTEXT, crs: ptr PJ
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
