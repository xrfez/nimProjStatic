# The raw binding of PROJ's search for the database's CRS like a given one, and
# of what builds a compound CRS to search with (proj.h). Not part of the public
# API: identify.nim wraps it.

import ./abi

{.push importc, cdecl, header: "proj.h".}

proc proj_identify*(
  ctx: ptr PJ_CONTEXT,
  obj: ptr PJ,
  authName: cstring,
  options: ConstCStringArray,
  outConfidence: ptr ptr UncheckedArray[cint],
): ptr PJ_OBJ_LIST

proc proj_int_list_destroy*(list: ptr UncheckedArray[cint])

proc proj_create_compound_crs*(
  ctx: ptr PJ_CONTEXT, crsName: cstring, horizCrs, vertCrs: ptr PJ
): ptr PJ

{.pop.}

when defined(nimProjStaticRunner):
  # The test runner's builds: PROJ's search cannot be made to fail from outside.
  var failIdentify* {.threadvar.}: bool ## every search returns no list
  var failIdentifyRead* {.threadvar.}: bool ## a match cannot be read from the list
