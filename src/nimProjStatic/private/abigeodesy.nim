# Raw binding of the part of PROJ's C API (proj.h) that measures on a map: a
# projected CRS put together from its parts. Names follow proj.h. Not part of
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
