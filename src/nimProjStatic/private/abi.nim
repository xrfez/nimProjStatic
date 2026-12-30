# Raw binding of the part of PROJ's C API (proj.h) this package uses, and the
# link to the static PROJ built by native/build.sh. Names follow proj.h.
# Not part of the public API: the modules beside this one wrap it.

when not defined(gcDestructors): # arc, atomicArc and orc define it
  # Check before looking for the native build. A first compile may download a
  # finished archive or spend minutes building from source.
  {.
    fatal:
      "nimProjStatic: compile with --mm:orc (the default since Nim 2.0) or --mm:arc. " &
      "This compile has another memory manager, set by --mm or --gc on the command " &
      "line or in a nim.cfg"
  .}

import std/os
import ./nativebuild
when not checkOnly:
  import std/strutils

const
  ProjVersion* = "9.9.1" ## The PROJ release the native build must hold.

  cpuName =
    when defined(amd64):
      "x86_64"
    elif defined(arm64):
      "aarch64"
    else:
      hostCPU

  targetName =
    when defined(windows):
      "windows-" & cpuName
    elif defined(linux):
      "linux-" & cpuName
    elif defined(macosx):
      "macos-" & cpuName
    else:
      "unsupported"

  # Paths are joined with '/', not os.`/`: in a cross-build that would use
  # the target's separator for files on the building machine.
  thisFile = currentSourcePath()
  moduleDir = thisFile[0 ..< thisFile.len - "/private/abi.nim".len] # .../nimProjStatic

when targetName == "unsupported":
  {.error: "nimProjStatic: only Linux, Windows and macOS are supported".}
when defined(windows):
  when sizeof(int) == 4:
    {.
      error:
        "nimProjStatic: 32-bit Windows is unsupported. Use the 64-bit Nim for x86-64."
    .}
  when defined(vcc):
    {.
      error:
        "nimProjStatic: vcc is unsupported for Windows. Use MinGW GCC or llvm-mingw Clang."
    .}
  when defined(clang_cl):
    {.
      error:
        "nimProjStatic: clang-cl is unsupported for Windows. Use MinGW GCC or llvm-mingw Clang."
    .}

const
  # The native build for the target: found or obtained by native/build.sh
  # (nativebuild.nim), unless -d:nimProjStaticNoAutoBuild.
  native = resolveNative(moduleDir & "/native/build.sh", targetName, ProjVersion)
  nativeDir = native.dir

when native.error.len > 0:
  {.error: native.error.}
when not checkOnly: # a check never links, and may run without the build
  when not fileExists(nativeDir & "/BUILD-INFO") or
      "proj=" & ProjVersion & "\n" notin staticRead(nativeDir & "/BUILD-INFO") or
      "complete=yes" notin staticRead(nativeDir & "/BUILD-INFO"):
    {.
      error:
        "nimProjStatic: the native build in " & nativeDir &
        " is not a finished build of PROJ " & ProjVersion
    .}

const
  libDir = nativeDir & "/lib/"
  earlyMacProj = defined(macosx) and compileOption("app", "lib")
  # libproj.a runs on UCRT, but most MinGW GCCs end the link with -lmsvcrt. A
  # stream of one runtime crashes in the other, so what GCC would add later is
  # drawn in here and finds UCRT:
  # - Force pthread_create so the thread library is drawn in before GCC's runtime.
  #   Name the static archive explicitly: -lpthread could pick the DLL.
  # - UCRT stands before mingwex too, which has its own cbrt, hypot and strtod.
  gccRuntime =
    " -Wl,-u,pthread_create -l:libpthread.a -lucrt -lmingwex -lmingw32 -lucrt"
  cxxRuntime =
    when defined(windows):
      " -lshell32 -lole32" & (when defined(gcc): gccRuntime else: "")
    elif defined(macosx):
      " -lc++"
    else:
      " -lstdc++ -lm -lpthread -ldl"
  projLib =
    when earlyMacProj:
      ""
    else:
      quoteShell(libDir & "libproj.a") & " "
  # -d:nimProjStaticExternalSqlite: the program supplies SQLite (see
  # private/sqlitecheck.nim), so none is linked from the native build.
  sqliteLib =
    when defined(nimProjStaticExternalSqlite):
      ""
    else:
      " " & quoteShell(libDir & "libsqlite3.a")

{.passC: "-I" & quoteShell(nativeDir & "/include").}
when (defined(linux) and compileOption("app", "lib")) or earlyMacProj:
  # A shared library's module-level code runs from a constructor of Nim's, and
  # constructors run in link order: libproj.a goes before Nim's objects so that
  # PROJ's run first. -u draws its members in that early.
  {.link: libDir & "libproj.a".}
  when defined(macosx):
    {.passL: "-Wl,-u,_proj_context_create".}
  else:
    {.passL: "-Wl,-u,proj_context_create".}
# Order matters for a static link: PROJ, then what it uses.
{.
  passL:
    projLib & quoteShell(libDir & "libtiff.a") & " " & quoteShell(libDir & "libz.a") &
    sqliteLib & cxxRuntime
.}

type
  PJ_CONTEXT* {.importc, header: "proj.h", incompleteStruct.} = object
  PJ* {.importc, header: "proj.h", incompleteStruct.} = object
  PJ_AREA* {.importc, header: "proj.h", incompleteStruct.} = object
  PJ_OBJ_LIST* {.importc, header: "proj.h", incompleteStruct.} = object

  PJ_OPERATION_FACTORY_CONTEXT* {.importc, header: "proj.h", incompleteStruct.} = object

  PJ_COORD* {.importc, header: "proj.h", union, bycopy.} = object
    v*: array[4, cdouble] ## x, y, z, t

  PJ_INFO* {.importc, header: "proj.h", bycopy.} = object
    major*, minor*, patch*: cint
    release*, version*, searchpath*: cstring

  PJ_PROJ_INFO* {.importc, header: "proj.h", bycopy.} = object
    id*, description*, definition*: cstring
    has_inverse*: cint
    accuracy*: cdouble

  ConstChar* {.importc: "const char", nodecl.} = char
    ## `const char`: `ptr ConstChar` is `const char *` and `ptr ptr ConstChar`
    ## is `const char **`, which C compilers check exactly (gcc 14 refuses a
    ## `char **` there), as in `PJ_LOG_FUNCTION`'s message and out-parameters.

  ConstCStringArray* {.importc: "const char *const *", nodecl.} = pointer
    ## `const char *const *`: a NULL-terminated list of strings PROJ reads
    ## (options, paths). Made from a `cstringArray` with `toConst`.

  ConstVoid* {.importc: "const void", nodecl.} = object
    ## `const void`: `ptr ConstVoid` is `const void *`.

  PJ_LOG_FUNCTION* = proc(appData: pointer, level: cint, msg: ptr ConstChar) {.cdecl.}

  PROJ_FILE_HANDLE* {.importc, header: "proj.h", incompleteStruct.} = object
  PROJ_OPEN_ACCESS* {.importc, header: "proj.h".} = cint
    ## A C enum: its own type name, so the callbacks' types match exactly.

  PROJ_FILE_API* {.importc, header: "proj.h", bycopy.} = object
    ## Every file PROJ opens itself (grids, init files, proj.ini) goes through
    ## these when set; SQLite's database files do not.
    version*: cint
    open_cbk*: proc(
      ctx: ptr PJ_CONTEXT,
      filename: ptr ConstChar,
      access: PROJ_OPEN_ACCESS,
      userData: pointer,
    ): ptr PROJ_FILE_HANDLE {.cdecl.}
    read_cbk*: proc(
      ctx: ptr PJ_CONTEXT,
      f: ptr PROJ_FILE_HANDLE,
      buffer: pointer,
      sizeBytes: csize_t,
      userData: pointer,
    ): csize_t {.cdecl.}
    write_cbk*: proc(
      ctx: ptr PJ_CONTEXT,
      f: ptr PROJ_FILE_HANDLE,
      buffer: ptr ConstVoid,
      sizeBytes: csize_t,
      userData: pointer,
    ): csize_t {.cdecl.}
    seek_cbk*: proc(
      ctx: ptr PJ_CONTEXT,
      f: ptr PROJ_FILE_HANDLE,
      offset: clonglong,
      whence: cint,
      userData: pointer,
    ): cint {.cdecl.}
    tell_cbk*: proc(
      ctx: ptr PJ_CONTEXT, f: ptr PROJ_FILE_HANDLE, userData: pointer
    ): culonglong {.cdecl.}
    close_cbk*:
      proc(ctx: ptr PJ_CONTEXT, f: ptr PROJ_FILE_HANDLE, userData: pointer) {.cdecl.}
    exists_cbk*: proc(
      ctx: ptr PJ_CONTEXT, filename: ptr ConstChar, userData: pointer
    ): cint {.cdecl.}
    mkdir_cbk*: proc(
      ctx: ptr PJ_CONTEXT, filename: ptr ConstChar, userData: pointer
    ): cint {.cdecl.}
    unlink_cbk*: proc(
      ctx: ptr PJ_CONTEXT, filename: ptr ConstChar, userData: pointer
    ): cint {.cdecl.}
    rename_cbk*: proc(
      ctx: ptr PJ_CONTEXT, oldPath, newPath: ptr ConstChar, userData: pointer
    ): cint {.cdecl.}

  # C enums, as their int values (proj.h).
  PJ_DIRECTION* = cint
  PJ_LOG_LEVEL* = cint
  PJ_COMPARISON_CRITERION* = cint
  PJ_WKT_TYPE* = cint
  PJ_PROJ_STRING_TYPE* = cint
  PJ_CATEGORY* = cint
  PROJ_GRID_AVAILABILITY_USE* = cint
  PROJ_SPATIAL_CRITERION* = cint

const
  PJ_FWD* = PJ_DIRECTION(1)
  PJ_INV* = PJ_DIRECTION(-1)

  PJ_LOG_NONE* = PJ_LOG_LEVEL(0)
  PJ_LOG_ERROR* = PJ_LOG_LEVEL(1)
  PJ_LOG_DEBUG* = PJ_LOG_LEVEL(2)

  PJ_COMP_STRICT* = PJ_COMPARISON_CRITERION(0)
  PJ_COMP_EQUIVALENT* = PJ_COMPARISON_CRITERION(1)
  PJ_COMP_EQUIVALENT_EXCEPT_AXIS_ORDER_GEOGCRS* = PJ_COMPARISON_CRITERION(2)

  PJ_WKT2_2015* = PJ_WKT_TYPE(0)
  PJ_WKT2_2019* = PJ_WKT_TYPE(2)
  PJ_WKT1_GDAL* = PJ_WKT_TYPE(4)
  PJ_WKT1_ESRI* = PJ_WKT_TYPE(5)

  PJ_PROJ_5* = PJ_PROJ_STRING_TYPE(0)
  PJ_PROJ_4* = PJ_PROJ_STRING_TYPE(1)

  PJ_CATEGORY_CRS* = PJ_CATEGORY(3)

  PROJ_GRID_AVAILABILITY_DISCARD_OPERATION_IF_MISSING_GRID* =
    PROJ_GRID_AVAILABILITY_USE(1)
  PROJ_GRID_AVAILABILITY_KNOWN_AVAILABLE* = PROJ_GRID_AVAILABILITY_USE(3)
  PROJ_SPATIAL_CRITERION_PARTIAL_INTERSECTION* = PROJ_SPATIAL_CRITERION(1)

  PROJ_OPEN_ACCESS_READ_ONLY* = PROJ_OPEN_ACCESS(0)

  PROJ_ERR_INVALID_OP* = 1024
  PROJ_ERR_COORD_TRANSFM* = 2048
  PROJ_ERR_COORD_TRANSFM_NO_OPERATION* = PROJ_ERR_COORD_TRANSFM + 3
  PROJ_ERR_OTHER* = 4096
  PROJ_ERR_OTHER_NO_INVERSE_OP* = PROJ_ERR_OTHER + 2

  # PROJ's name for its embedded database (src/iso19111/factory.cpp,
  # EMBEDDED_PROJ_DB): as the database path it opens the copy in the library.
  EmbeddedProjDb* = "__embedded_proj_db__"

template toConst*(a: cstringArray): ConstCStringArray =
  ## `a` as the `const char *const *` PROJ takes.
  cast[ConstCStringArray](a)

func cstr*(s: cstring): string {.inline.} =
  ## `s` as a Nim string, "" for NULL.
  if s == nil:
    ""
  else:
    $s

func cstr*(s: ptr ConstChar): string {.inline.} =
  ## `s` as a Nim string, "" for NULL.
  if s == nil:
    ""
  else:
    $cast[cstring](s)

{.push importc, cdecl, header: "proj.h".}

proc proj_info*(): PJ_INFO

proc proj_context_create*(): ptr PJ_CONTEXT
proc proj_context_destroy*(ctx: ptr PJ_CONTEXT): ptr PJ_CONTEXT {.discardable.}
proc proj_context_set_search_paths*(
  ctx: ptr PJ_CONTEXT, countPaths: cint, paths: ConstCStringArray
)

proc proj_context_set_database_path*(
  ctx: ptr PJ_CONTEXT, dbPath: cstring, auxDbPaths, options: ConstCStringArray
): cint

proc proj_context_set_user_writable_directory*(
  ctx: ptr PJ_CONTEXT, path: cstring, create: cint
)

proc proj_context_set_fileapi*(
  ctx: ptr PJ_CONTEXT, fileapi: ptr PROJ_FILE_API, userData: pointer
): cint

proc proj_context_get_database_metadata*(ctx: ptr PJ_CONTEXT, key: cstring): cstring
proc proj_context_set_enable_network*(ctx: ptr PJ_CONTEXT, enabled: cint): cint
proc proj_log_level*(
  ctx: ptr PJ_CONTEXT, level: PJ_LOG_LEVEL
): PJ_LOG_LEVEL {.discardable.}

proc proj_log_func*(ctx: ptr PJ_CONTEXT, appData: pointer, logf: PJ_LOG_FUNCTION)

proc proj_context_errno*(ctx: ptr PJ_CONTEXT): cint
proc proj_context_errno_string*(ctx: ptr PJ_CONTEXT, err: cint): cstring
proc proj_errno*(p: ptr PJ): cint
proc proj_errno_reset*(p: ptr PJ): cint {.discardable.}

proc proj_create*(ctx: ptr PJ_CONTEXT, definition: cstring): ptr PJ
proc proj_destroy*(p: ptr PJ): ptr PJ {.discardable.}
proc proj_is_crs*(p: ptr PJ): cint
proc proj_get_name*(p: ptr PJ): cstring
proc proj_get_id_auth_name*(p: ptr PJ, index: cint): cstring
proc proj_get_id_code*(p: ptr PJ, index: cint): cstring
proc proj_as_wkt*(
  ctx: ptr PJ_CONTEXT, p: ptr PJ, kind: PJ_WKT_TYPE, options: ConstCStringArray
): cstring

proc proj_as_proj_string*(
  ctx: ptr PJ_CONTEXT, p: ptr PJ, kind: PJ_PROJ_STRING_TYPE, options: ConstCStringArray
): cstring

proc proj_create_from_database*(
  ctx: ptr PJ_CONTEXT,
  authName, code: cstring,
  category: PJ_CATEGORY,
  usePROJAlternativeGridNames: cint,
  options: ConstCStringArray,
): ptr PJ

proc proj_is_deprecated*(p: ptr PJ): cint
proc proj_as_projjson*(
  ctx: ptr PJ_CONTEXT, p: ptr PJ, options: ConstCStringArray
): cstring

proc proj_is_equivalent_to_with_ctx*(
  ctx: ptr PJ_CONTEXT, a, b: ptr PJ, criterion: PJ_COMPARISON_CRITERION
): cint

proc proj_get_area_of_use*(
  ctx: ptr PJ_CONTEXT,
  p: ptr PJ,
  west, south, east, north: ptr cdouble,
  areaName: ptr ptr ConstChar,
): cint

proc proj_get_domain_count*(p: ptr PJ): cint
proc proj_get_area_of_use_ex*(
  ctx: ptr PJ_CONTEXT,
  p: ptr PJ,
  domainIdx: cint,
  west, south, east, north: ptr cdouble,
  areaName: ptr ptr ConstChar,
): cint

proc proj_area_create*(): ptr PJ_AREA
proc proj_area_set_bbox*(area: ptr PJ_AREA, west, south, east, north: cdouble)
proc proj_area_destroy*(area: ptr PJ_AREA)

proc proj_create_crs_to_crs_from_pj*(
  ctx: ptr PJ_CONTEXT,
  source, target: ptr PJ,
  area: ptr PJ_AREA,
  options: ConstCStringArray,
): ptr PJ

proc proj_normalize_for_visualization*(ctx: ptr PJ_CONTEXT, p: ptr PJ): ptr PJ
proc proj_trans*(p: ptr PJ, direction: PJ_DIRECTION, coord: PJ_COORD): PJ_COORD
proc proj_trans_bounds*(
  ctx: ptr PJ_CONTEXT,
  p: ptr PJ,
  direction: PJ_DIRECTION,
  xmin, ymin, xmax, ymax: cdouble,
  outXmin, outYmin, outXmax, outYmax: ptr cdouble,
  densify: cint,
): cint

proc proj_degree_input*(p: ptr PJ, direction: PJ_DIRECTION): cint
proc proj_degree_output*(p: ptr PJ, direction: PJ_DIRECTION): cint
proc proj_trans_generic*(
  p: ptr PJ,
  direction: PJ_DIRECTION,
  x: ptr cdouble,
  sx, nx: csize_t,
  y: ptr cdouble,
  sy, ny: csize_t,
  z: ptr cdouble,
  sz, nz: csize_t,
  t: ptr cdouble,
  st, nt: csize_t,
): csize_t

proc proj_trans_get_last_used_operation*(p: ptr PJ): ptr PJ
proc proj_pj_info*(p: ptr PJ): PJ_PROJ_INFO

proc proj_create_operation_factory_context*(
  ctx: ptr PJ_CONTEXT, authority: cstring
): ptr PJ_OPERATION_FACTORY_CONTEXT

proc proj_operation_factory_context_destroy*(fctx: ptr PJ_OPERATION_FACTORY_CONTEXT)
proc proj_operation_factory_context_set_allow_ballpark_transformations*(
  ctx: ptr PJ_CONTEXT, fctx: ptr PJ_OPERATION_FACTORY_CONTEXT, allow: cint
)

proc proj_operation_factory_context_set_area_of_interest*(
  ctx: ptr PJ_CONTEXT,
  fctx: ptr PJ_OPERATION_FACTORY_CONTEXT,
  west, south, east, north: cdouble,
)

proc proj_operation_factory_context_set_spatial_criterion*(
  ctx: ptr PJ_CONTEXT,
  fctx: ptr PJ_OPERATION_FACTORY_CONTEXT,
  criterion: PROJ_SPATIAL_CRITERION,
)

proc proj_operation_factory_context_set_grid_availability_use*(
  ctx: ptr PJ_CONTEXT,
  fctx: ptr PJ_OPERATION_FACTORY_CONTEXT,
  use: PROJ_GRID_AVAILABILITY_USE,
)

proc proj_create_operations*(
  ctx: ptr PJ_CONTEXT, source, target: ptr PJ, fctx: ptr PJ_OPERATION_FACTORY_CONTEXT
): ptr PJ_OBJ_LIST

proc proj_list_get_count*(list: ptr PJ_OBJ_LIST): cint
proc proj_list_get*(ctx: ptr PJ_CONTEXT, list: ptr PJ_OBJ_LIST, index: cint): ptr PJ
proc proj_list_destroy*(list: ptr PJ_OBJ_LIST)

proc proj_coordoperation_get_accuracy*(ctx: ptr PJ_CONTEXT, op: ptr PJ): cdouble
proc proj_coordoperation_is_instantiable*(ctx: ptr PJ_CONTEXT, op: ptr PJ): cint
proc proj_coordoperation_has_ballpark_transformation*(
  ctx: ptr PJ_CONTEXT, op: ptr PJ
): cint

proc proj_concatoperation_get_step_count*(ctx: ptr PJ_CONTEXT, op: ptr PJ): cint
proc proj_concatoperation_get_step*(ctx: ptr PJ_CONTEXT, op: ptr PJ, i: cint): ptr PJ

proc proj_grid_get_info_from_database*(
  ctx: ptr PJ_CONTEXT,
  gridName: cstring,
  outFullName, outPackageName, outUrl: ptr ptr ConstChar,
  outDirectDownload, outOpenLicense, outAvailable: ptr cint,
): cint ## 0 when the database does not know the grid; nothing is written then.

proc proj_coordoperation_get_grid_used_count*(ctx: ptr PJ_CONTEXT, op: ptr PJ): cint
proc proj_coordoperation_get_grid_used*(
  ctx: ptr PJ_CONTEXT,
  op: ptr PJ,
  index: cint,
  shortName, fullName, packageName, url: ptr ptr ConstChar,
  directDownload, openLicense, available: ptr cint,
): cint

{.pop.}

# Opaque function pointers. We pass only nil and never call the old handlers.
type TIFFErrorHandler = proc() {.cdecl.}

proc TIFFSetErrorHandler*(
  handler: TIFFErrorHandler
): TIFFErrorHandler {.importc, cdecl.}

proc TIFFSetWarningHandler*(
  handler: TIFFErrorHandler
): TIFFErrorHandler {.importc, cdecl.}

# The files compiled into the library with PROJ's EMBED_RESOURCE_FILES
# (proj.ini and its init files such as "ITRF2014"), by bare name. Not in
# proj.h: generated by PROJ's build (embedded_resources.c), C linkage.
proc pj_get_embedded_resource*(
  filename: ptr ConstChar, size: ptr cuint
): ptr UncheckedArray[uint8] {.importc, cdecl.}

type
  PJ_TYPE* {.importc, header: "proj.h".} = cint
  PJ_ELLIPSOIDAL_CS_2D_TYPE* {.importc, header: "proj.h".} = cint
  PJ_COORDINATE_SYSTEM_TYPE* {.importc, header: "proj.h".} = cint

# C enum members by their C names (the compiler checks them against proj.h).
var
  PJ_TYPE_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_GEOCENTRIC_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_GEODETIC_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_GEOGRAPHIC_2D_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_GEOGRAPHIC_3D_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_COMPOUND_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_BOUND_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_VERTICAL_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_PROJECTED_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_DERIVED_PROJECTED_CRS* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_CONVERSION* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_TYPE_CONCATENATED_OPERATION* {.importc, header: "proj.h", nodecl.}: PJ_TYPE
  PJ_ELLPS2D_LONGITUDE_LATITUDE* {.importc, header: "proj.h", nodecl.}:
    PJ_ELLIPSOIDAL_CS_2D_TYPE
  PJ_CS_TYPE_ELLIPSOIDAL* {.importc, header: "proj.h", nodecl.}:
    PJ_COORDINATE_SYSTEM_TYPE

{.push importc, cdecl, header: "proj.h".}

proc proj_create_from_name*(
  ctx: ptr PJ_CONTEXT,
  authName, searchedName: cstring,
  types: ptr PJ_TYPE,
  typesCount: csize_t,
  approximateMatch: cint,
  limitResultCount: csize_t,
  options: ConstCStringArray,
): ptr PJ_OBJ_LIST

proc proj_get_type*(p: ptr PJ): PJ_TYPE
proc proj_crs_get_coordinate_system*(ctx: ptr PJ_CONTEXT, crs: ptr PJ): ptr PJ
proc proj_cs_get_axis_count*(ctx: ptr PJ_CONTEXT, cs: ptr PJ): cint
proc proj_cs_get_type*(ctx: ptr PJ_CONTEXT, cs: ptr PJ): PJ_COORDINATE_SYSTEM_TYPE
proc proj_cs_get_axis_info*(
  ctx: ptr PJ_CONTEXT,
  cs: ptr PJ,
  index: cint,
  name, abbrev, direction: ptr ptr ConstChar,
  unitConvFactor: ptr cdouble,
  unitName, unitAuthName, unitCode: ptr ptr ConstChar,
): cint

proc proj_crs_get_sub_crs*(ctx: ptr PJ_CONTEXT, crs: ptr PJ, index: cint): ptr PJ
proc proj_get_source_crs*(ctx: ptr PJ_CONTEXT, p: ptr PJ): ptr PJ
proc proj_get_target_crs*(ctx: ptr PJ_CONTEXT, p: ptr PJ): ptr PJ
proc proj_crs_get_geodetic_crs*(ctx: ptr PJ_CONTEXT, crs: ptr PJ): ptr PJ
proc proj_crs_get_coordoperation*(ctx: ptr PJ_CONTEXT, crs: ptr PJ): ptr PJ
proc proj_coordoperation_get_method_info*(
  ctx: ptr PJ_CONTEXT, op: ptr PJ, name, authName, code: ptr ptr ConstChar
): cint

proc proj_coordoperation_get_param_count*(ctx: ptr PJ_CONTEXT, op: ptr PJ): cint
proc proj_coordoperation_get_param*(
  ctx: ptr PJ_CONTEXT,
  op: ptr PJ,
  index: cint,
  name, authName, code: ptr ptr ConstChar,
  value: ptr cdouble,
  valueString: ptr ptr ConstChar,
  unitConvFactor: ptr cdouble,
  unitName, unitAuthName, unitCode, unitCategory: ptr ptr ConstChar,
): cint

proc proj_crs_get_datum_forced*(ctx: ptr PJ_CONTEXT, crs: ptr PJ): ptr PJ
proc proj_get_ellipsoid*(ctx: ptr PJ_CONTEXT, p: ptr PJ): ptr PJ
proc proj_ellipsoid_get_parameters*(
  ctx: ptr PJ_CONTEXT,
  ellipsoid: ptr PJ,
  semiMajorMetre, semiMinorMetre: ptr cdouble,
  isSemiMinorComputed: ptr cint,
  invFlattening: ptr cdouble,
): cint

proc proj_get_prime_meridian*(ctx: ptr PJ_CONTEXT, p: ptr PJ): ptr PJ
proc proj_prime_meridian_get_parameters*(
  ctx: ptr PJ_CONTEXT,
  pm: ptr PJ,
  longitude, unitConvFactor: ptr cdouble,
  unitName: ptr ptr ConstChar,
): cint

proc proj_create_ellipsoidal_2D_cs*(
  ctx: ptr PJ_CONTEXT,
  kind: PJ_ELLIPSOIDAL_CS_2D_TYPE,
  unitName: cstring,
  unitConvFactor: cdouble,
): ptr PJ

proc proj_create_geographic_crs*(
  ctx: ptr PJ_CONTEXT,
  crsName, datumName, ellpsName: cstring,
  semiMajorMetre, invFlattening: cdouble,
  primeMeridianName: cstring,
  primeMeridianOffset: cdouble,
  pmAngularUnits: cstring,
  pmUnitsConv: cdouble,
  ellipsoidalCs: ptr PJ,
): ptr PJ

proc proj_coordoperation_requires_per_coordinate_input_time*(
  ctx: ptr PJ_CONTEXT, op: ptr PJ
): cint

{.pop.}

type
  # The structs of the database's CRS list (proj.h), field for field and in
  # the C order; the C compiler takes their layout from the header.
  PROJ_CRS_INFO* {.importc, header: "proj.h", bycopy.} = object
    auth_name*, code*, name*: cstring
    typ* {.importc: "type".}: PJ_TYPE
    deprecated*: cint
    bbox_valid*: cint
    west_lon_degree*, south_lat_degree*, east_lon_degree*, north_lat_degree*: cdouble
    area_name*, projection_method_name*, celestial_body_name*: cstring

  PROJ_CRS_LIST_PARAMETERS* {.importc, header: "proj.h", bycopy.} = object
    types*: ptr PJ_TYPE ## `const PJ_TYPE *`
    typesCount*: csize_t
    crs_area_of_use_contains_bbox*: cint
    bbox_valid*: cint
    west_lon_degree*, south_lat_degree*, east_lon_degree*, north_lat_degree*: cdouble
    allow_deprecated*: cint
    celestial_body_name*: cstring

{.push importc, cdecl, header: "proj.h".}

proc proj_get_crs_list_parameters_create*(): ptr PROJ_CRS_LIST_PARAMETERS
proc proj_get_crs_list_parameters_destroy*(params: ptr PROJ_CRS_LIST_PARAMETERS)
proc proj_get_crs_info_list_from_database*(
  ctx: ptr PJ_CONTEXT,
  authName: cstring,
  params: ptr PROJ_CRS_LIST_PARAMETERS,
  outResultCount: ptr cint,
): ptr UncheckedArray[ptr PROJ_CRS_INFO]

proc proj_crs_info_list_destroy*(list: ptr UncheckedArray[ptr PROJ_CRS_INFO])

{.pop.}
