## The coordinate reference systems in PROJ's database, listed so a caller can
## build a name search (a picker, a filter box). `newCrs` then makes the one
## the user chose, from its `CrsInfo.id`.

import std/options
import private/[abi, core]
import errors, context, transform

type
  CrsKind* = enum
    ## The kinds of CRS the database lists.
    ckGeographic2D ## longitude and latitude, such as EPSG:4326
    ckGeographic3D ## with an ellipsoidal height
    ckGeocentric ## Earth-centred X, Y, Z
    ckProjected ## a map projection, such as a UTM zone
    ckVertical ## heights or depths
    ckCompound ## a horizontal CRS with a vertical one
    ckEngineering ## a local, site-specific system
    ckBound ## a CRS with the transformation to WGS 84 attached
    ckDerivedProjected ## a projected CRS defined from another by a conversion
    ckOther ## any other kind

  CrsInfo* = object
    ## One database entry: plain data, valid after the context is gone.
    authority*: string ## such as "EPSG"
    code*: string ## such as "4326"
    name*: string ## such as "WGS 84 / UTM zone 14N"
    kind*: CrsKind
    deprecated*: bool
    areaName*: string ## the area of use in words; "" when none
    area*: Option[LonLatBox] ## the area of use; none when the database has none
    projectionMethod*: string ## such as "Transverse Mercator"; "" for a CRS
                              ## that is not projected, and for some that are

func id*(i: CrsInfo): string =
  ## "AUTHORITY:CODE", such as "EPSG:4326": the text `newCrs` takes.
  i.authority & ":" & i.code

proc kindOf(t: PJ_TYPE): CrsKind =
  if t == PJ_TYPE_GEOGRAPHIC_2D_CRS: ckGeographic2D
  elif t == PJ_TYPE_GEOGRAPHIC_3D_CRS: ckGeographic3D
  elif t == PJ_TYPE_GEOCENTRIC_CRS: ckGeocentric
  elif t == PJ_TYPE_PROJECTED_CRS: ckProjected
  elif t == PJ_TYPE_VERTICAL_CRS: ckVertical
  elif t == PJ_TYPE_COMPOUND_CRS: ckCompound
  elif t == PJ_TYPE_ENGINEERING_CRS: ckEngineering
  elif t == PJ_TYPE_BOUND_CRS: ckBound
  elif t == PJ_TYPE_DERIVED_PROJECTED_CRS: ckDerivedProjected
  else: ckOther

proc cType(k: CrsKind): PJ_TYPE =
  case k
  of ckGeographic2D: PJ_TYPE_GEOGRAPHIC_2D_CRS
  of ckGeographic3D: PJ_TYPE_GEOGRAPHIC_3D_CRS
  of ckGeocentric: PJ_TYPE_GEOCENTRIC_CRS
  of ckProjected: PJ_TYPE_PROJECTED_CRS
  of ckVertical: PJ_TYPE_VERTICAL_CRS
  of ckCompound: PJ_TYPE_COMPOUND_CRS
  of ckEngineering: PJ_TYPE_ENGINEERING_CRS
  of ckBound: PJ_TYPE_BOUND_CRS
  of ckDerivedProjected: PJ_TYPE_DERIVED_PROJECTED_CRS
  of ckOther: PJ_TYPE_OTHER_CRS

proc crsCatalog*(ctx: ProjContext; kinds = {ckProjected, ckGeographic2D};
    authority = "EPSG"; deprecated = false): seq[CrsInfo] =
  ## The CRS of `kinds` that the embedded database holds for `authority`
  ## ("" for every authority), in the database's order. An empty `kinds` lists
  ## every kind. Deprecated entries are left out unless `deprecated` is true
  ## (they are then listed with the rest, marked in `CrsInfo.deprecated`).
  ##
  ## The list is plain data, safe to keep and to sort or filter by name; make
  ## the CRS itself with `newCrs(info.id)`. A full listing of the 6,071
  ## projected and geographic 2D EPSG systems takes about 40 ms (release
  ## build, measured with EPSG v12); build the list once and keep it. Raises `ProjError` when PROJ cannot read its
  ## database, and `ProjThreadError` on another thread than the context's.
  runnableExamples:
    import std/[options, strutils]
    import nimProjStatic
    let ctx = newProjContext()
    let all = ctx.crsCatalog()
    doAssert all.len > 5000
    var found = 0
    for info in all:
      if "Texas South Central" in info.name and info.kind == ckProjected:
        inc found
        doAssert info.area.isSome
    doAssert found > 0
    doAssert ctx.newCrs(all[0].id).id == all[0].id
  let c = ctx.state
  c.clearLog()
  let params = proj_get_crs_list_parameters_create()
  if params == nil:
    raise (ref ProjError)(msg: "PROJ could not allocate the CRS list parameters")
  var types: seq[PJ_TYPE]
  var list: ptr UncheckedArray[ptr PROJ_CRS_INFO] = nil
  try:
    for k in kinds:
      types.add cType(k)
    if types.len > 0:
      params.types = addr types[0] # PROJ reads it during the call only
      params.typesCount = csize_t(types.len)
    params.allow_deprecated = cint(deprecated)
    var count: cint = 0
    list = proj_get_crs_info_list_from_database(c.handle,
      if authority.len == 0: nil else: authority.cstring, params, addr count)
    if list == nil:
      raise failure(ProjError, "cannot list the CRS of '" & authority & "'", c,
        proj_context_errno(c.handle))
    result = newSeqOfCap[CrsInfo](count)
    for i in 0 ..< int(count):
      let p = list[i]
      var info = CrsInfo(authority: cstr(p.auth_name), code: cstr(p.code),
        name: cstr(p.name), kind: kindOf(p.typ), deprecated: p.deprecated != 0,
        areaName: cstr(p.area_name),
        projectionMethod: cstr(p.projection_method_name))
      if p.bbox_valid != 0:
        info.area = some(LonLatBox(west: p.west_lon_degree,
          south: p.south_lat_degree, east: p.east_lon_degree,
          north: p.north_lat_degree))
      result.add move(info)
  finally:
    if list != nil:
      proj_crs_info_list_destroy(list)
    proj_get_crs_list_parameters_destroy(params)
    c.clearLog()
