## The coordinate reference systems in PROJ's database: all of them
## (`crsCatalog`, for a picker or a filter box) or those that match words or a
## place (`findCrs`). `newCrs` then makes the one the user chose, from its
## `CrsInfo.id`.

import std/[math, options, strutils]
import private/[abi, box, core]
import errors, context, transform

type
  CrsKind* = enum
    ## The kinds of CRS PROJ's database list tells apart.
    ckGeographic2D ## longitude and latitude, such as EPSG:4326
    ckGeographic3D ## with an ellipsoidal height
    ckGeocentric ## Earth-centred X, Y, Z
    ckProjected ## a map projection, such as a UTM zone
    ckVertical ## heights or depths
    ckCompound ## a horizontal CRS with a vertical one
    ckOther
      ## any other kind: PROJ's list does not tell engineering and
      ## derived projected systems apart

  CrsInfo* = object ## One database entry: plain data, valid after the context is gone.
    authority*: string ## such as "EPSG"
    code*: string ## such as "4326"
    name*: string ## such as "WGS 84 / UTM zone 14N"
    kind*: CrsKind
    deprecated*: bool
    areaName*: string ## the area of use in words; "" when none
    area*: Option[LonLatBox] ## the area of use; none when the database has none
    projectionMethod*: string
      ## such as "Transverse Mercator"; "" for a CRS
      ## that is not projected, and for some that are

func id*(i: CrsInfo): string =
  ## "AUTHORITY:CODE", such as "EPSG:4326": the text `newCrs` takes.
  i.authority & ":" & i.code

proc kindOf(t: PJ_TYPE): CrsKind =
  if t == PJ_TYPE_GEOGRAPHIC_2D_CRS:
    ckGeographic2D
  elif t == PJ_TYPE_GEOGRAPHIC_3D_CRS:
    ckGeographic3D
  elif t == PJ_TYPE_GEOCENTRIC_CRS:
    ckGeocentric
  elif t == PJ_TYPE_PROJECTED_CRS:
    ckProjected
  elif t == PJ_TYPE_VERTICAL_CRS:
    ckVertical
  elif t == PJ_TYPE_COMPOUND_CRS:
    ckCompound
  else:
    ckOther

proc crsCatalog*(
    ctx: ProjContext,
    kinds = {ckProjected, ckGeographic2D},
    authority = "EPSG",
    deprecated = false,
    body = "Earth",
): seq[CrsInfo] =
  ## The CRS of `kinds` that the embedded database holds for `authority`
  ## ("" for every authority) on the celestial `body` ("" for every body: the
  ## IAU_2015 authority lists the systems of other planets). The list keeps
  ## PROJ's order by authority. Within each authority, codes stored as numbers
  ## come first in numeric order, followed by codes stored as text in text
  ## order. An empty `kinds` lists every kind.
  ## Deprecated entries are left out unless `deprecated` is true (they are
  ## then listed with the rest, marked in `CrsInfo.deprecated`).
  ##
  ## The list is plain data, safe to keep and to sort or filter by name; make
  ## the CRS itself with `ctx.newCrs(info.id)`. Kinds are filtered here, after
  ## PROJ's list is read, which takes about 70 ms (release build, EPSG v13.102)
  ## whatever `kinds` is; build the list once and keep it. Raises
  ## `ProjError` when PROJ cannot read its database, and `ProjThreadError` on
  ## another thread than the context's.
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
  var list: ptr UncheckedArray[ptr PROJ_CRS_INFO] = nil
  try:
    if body.len > 0:
      params.celestial_body_name = body.cstring # read during the call only
    params.allow_deprecated = cint(deprecated)
    var count: cint = 0
    list = proj_get_crs_info_list_from_database(
      c.handle, if authority.len == 0: nil else: authority.cstring, params, addr count
    )
    if list == nil:
      raise failure(
        ProjError,
        "cannot list the CRS of '" & authority & "'",
        c,
        proj_context_errno(c.handle),
      )
    result = newSeqOfCap[CrsInfo](
      if kinds.len == 0:
        int(count)
      else:
        0
    )
    for i in 0 ..< int(count):
      let p = list[i]
      let kind = kindOf(p.typ)
      if kinds.len > 0 and kind notin kinds:
        continue
      var info = CrsInfo(
        authority: cstr(p.auth_name),
        code: cstr(p.code),
        name: cstr(p.name),
        kind: kind,
        deprecated: p.deprecated != 0,
        areaName: cstr(p.area_name),
        projectionMethod: cstr(p.projection_method_name),
      )
      if p.bbox_valid != 0:
        info.area = some(
          LonLatBox(
            west: p.west_lon_degree,
            south: p.south_lat_degree,
            east: p.east_lon_degree,
            north: p.north_lat_degree,
          )
        )
      result.add move(info)
  finally:
    if list != nil:
      proj_crs_info_list_destroy(list)
    proj_get_crs_list_parameters_destroy(params)
    c.clearLog()

proc findCrs*(
    ctx: ProjContext,
    words = "",
    place = none(Coord),
    kinds = {ckProjected, ckGeographic2D},
    authority = "EPSG",
    deprecated = false,
): seq[CrsInfo] =
  ## The CRS whose name holds all the blank-separated `words`, in any order,
  ## ignoring case, and whose area of use holds `place`. Leave out either one,
  ## but not both. A word may be any part of a name ("14n", "tex").
  ##
  ## `place` is longitude `x` and latitude `y` in degrees; its `z` and `t` are
  ## not read. The edges of an area count as inside, an area may cross the
  ## antimeridian, and a longitude outside -180..180 is the same place as the
  ## one inside it. With a `place`, a CRS without a stated area is not listed.
  ##
  ## Names equal to `words` (ignoring case and blanks at the ends or in runs)
  ## come first; otherwise the order is
  ## that of `crsCatalog`, which also says what `kinds`, `authority` and
  ## `deprecated` choose. Nothing found gives an empty list. Only systems of
  ## Earth are searched: `authority = "IAU_2015"` gives the few of its systems
  ## that the database counts as Earth's (36 of 2189 by default). For other
  ## bodies use `crsCatalog(body = ...)`.
  ##
  ## It lists and never chooses: the list may hold systems that differ in
  ## unit, datum or axes. Make the one chosen with `ctx.newCrs(info.id)`.
  ##
  ## Every call reads the whole list: a call takes about 70 ms (release build,
  ## EPSG v13.102). To search at each keystroke, keep the list of `crsCatalog`
  ## and filter that.
  ##
  ## Raises `ValueError` when `words` is blank and there is no `place`, or when
  ## the place's longitude or latitude is NaN or infinite or its latitude is
  ## beyond 90; `ProjError` when PROJ cannot read its database, and
  ## `ProjThreadError` on another thread than the context's.
  runnableExamples:
    import std/options
    import nimProjStatic
    let ctx = newProjContext()
    let found = ctx.findCrs("texas central", some(Coord(x: -99.5, y: 30.5)))
    var ids: seq[string]
    for info in found:
      ids.add info.id
    doAssert "EPSG:2277" in ids
    doAssert ctx.findCrs("wgs 84")[0].id == "EPSG:4326"
  let wanted = words.toLowerAscii.splitWhitespace
  if wanted.len == 0 and place.isNone:
    raise newException(ValueError, "findCrs needs words or a place")
  if place.isSome:
    let p = place.get
    if classify(p.x) in {fcNan, fcInf, fcNegInf} or not (abs(p.y) <= 90):
      raise newException(
        ValueError,
        "findCrs: not a longitude and latitude: (" & $p.x & ", " & $p.y & ")",
      )
  let whole = words.splitWhitespace.join(" ")
  var all = ctx.crsCatalog(kinds, authority, deprecated)
  var others: seq[CrsInfo] = @[]
  for info in all.mitems:
    let name = info.name.toLowerAscii
    var matches =
      place.isNone or
      (info.area.isSome and info.area.get.holds(place.get.x, place.get.y))
    for word in wanted:
      matches = matches and word in name
    if matches:
      if cmpIgnoreCase(info.name.splitWhitespace.join(" "), whole) == 0:
        result.add move(info)
      else:
        others.add move(info)
  for info in others.mitems:
    result.add move(info)
