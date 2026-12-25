## Coordinate reference systems.
##
## A `Crs` is made from an authority code ("EPSG:4326"), WKT (1 or 2), PROJ
## JSON, a PROJ string with `+type=crs` or a name ("WGS 84"), read with
## the context's embedded database.

import std/strutils
import private/[abi, core]
import errors, context

export core.Crs, core.isNil

type
  WktVersion* = enum
    ## The WKT dialects `toWkt` writes.
    wkt2019 ## WKT2:2019 (ISO 19162:2019)
    wkt2015 ## WKT2:2015 (ISO 19162:2015)
    wkt1Gdal ## WKT1 as GDAL writes it
    wkt1Esri ## WKT1 as ESRI writes it

  Axis* = object ## One axis of a CRS's coordinate system.
    name*: string ## such as "Easting" or "Geodetic latitude"
    abbreviation*: string ## such as "E" or "Lat"
    direction*: string
      ## PROJ's word: "east", "north", "up", "south",
      ## "west", "geocentricX", ...
    unitName*: string ## such as "metre", "US survey foot", "degree", "grad"
    unitFactor*: float ## the unit in metres (linear) or radians (angular)
    angular*: bool ## an angle: a geographic CRS's longitude or latitude

proc found(c: CtxRef, name: string, approximate: cint): string =
  # Up to five CRS that PROJ's search by name finds, each on a line with its
  # code. The exact search takes whole names and alternative names in any case.
  let types = [PJ_TYPE_CRS]
  let list = proj_create_from_name(
    c.handle, nil, name.cstring, addr types[0], 1, approximate, 5, nil
  )
  for i in 0.cint ..< proj_list_get_count(list):
    let pj = proj_list_get(c.handle, list, i)
    result.add "\n  " & cstr(proj_get_name(pj)) & " (" &
      cstr(proj_get_id_auth_name(pj, 0)) & ":" & cstr(proj_get_id_code(pj, 0)) & ")"
    proj_destroy(pj)
  proj_list_destroy(list)

proc checkName(c: CtxRef, pj: ptr PJ, text, what: string) =
  # A shorter spelling can itself be a whole name or alias, e.g. SIRGAS.
  let name = cstr(proj_get_name(pj)).replace(" ", "").toLowerAscii
  let part = text.replace(" ", "").toLowerAscii
  if part.len < name.len and part in name and found(c, text, approximate = 0).len == 0:
    raise (ref ProjDefinitionError)(
      msg: what & ": name is not whole" & found(c, text, approximate = 1)
    )

proc newCrs*(ctx: ProjContext, definition: string): Crs =
  ## Reads an authority code ("EPSG:4326", "OGC:CRS84"), a compound code
  ## ("EPSG:2277+5703"), a URN ("urn:ogc:def:crs:EPSG::4326"), an OGC URL,
  ## WKT, PROJ JSON, a PROJ string with `+type=crs`, a name or an alternative
  ## name. "A + B" joins two names.
  ##
  ## Raises `ProjDefinitionError` if PROJ cannot read the text or it describes
  ## something other than a CRS. If the text is only part of the name found
  ## (ignoring case and spaces) and has no exact match, the same error lists
  ## up to five candidates with codes. Check `name` and `id` or use a code.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let wgs84 = ctx.newCrs("EPSG:4326")
    doAssert wgs84.name == "WGS 84"
    doAssertRaises(ProjDefinitionError):
      discard ctx.newCrs("EPSG:99999999")
  let c = ctx.state
  c.clearLog()
  let what = "cannot read CRS '" & definition & "'"
  let pj = proj_create(c.handle, definition.cstring)
  if pj == nil:
    raise failure(ProjDefinitionError, what, c, proj_context_errno(c.handle))
  if proj_is_crs(pj) == 0:
    proj_destroy(pj)
    var hint = "it is not a CRS"
    if definition.contains("+proj=") and not definition.contains("+type=crs"):
      hint.add " (a PROJ string for a CRS needs +type=crs)"
    raise (ref ProjDefinitionError)(msg: what & ": " & hint)
  result = toCrs(c, pj)
  # Only the bytes PROJ saw, up to the first NUL, without the blanks PROJ drops
  # before the text (once, not in each part of "A + B").
  let text = ($definition.cstring).strip(
    leading = true, trailing = false, chars = {' ', '\t', '\r', '\n'}
  )
  # A compound PROJ assembled from two names has no identifier of its own.
  if " + " in text and proj_get_type(pj) == PJ_TYPE_COMPOUND_CRS and
      proj_get_id_code(pj, 0) == nil:
    let parts = text.split(" + ", maxsplit = 1)
    for i, part in parts:
      let sub = toCrs(c, proj_crs_get_sub_crs(c.handle, pj, cint(i)))
      checkName(c, sub.pj, part, what)
  else:
    checkName(c, pj, text, what)
  c.clearLog()

proc axesOf(c: CtxRef, pj: ptr PJ, into: var seq[Axis]) =
  # The axes of pj: a compound CRS's horizontal then vertical ones, a bound
  # CRS's base CRS's.
  let kind = proj_get_type(pj)
  if kind == PJ_TYPE_COMPOUND_CRS:
    for i in 0'i32 .. 1'i32:
      let sub = proj_crs_get_sub_crs(c.handle, pj, i)
      if sub != nil:
        try:
          axesOf(c, sub, into)
        finally:
          proj_destroy(sub)
  elif kind == PJ_TYPE_BOUND_CRS:
    let base = proj_get_source_crs(c.handle, pj)
    if base != nil:
      try:
        axesOf(c, base, into)
      finally:
        proj_destroy(base)
  else:
    let cs = proj_crs_get_coordinate_system(c.handle, pj)
    if cs != nil:
      try:
        let angular = proj_cs_get_type(c.handle, cs) == PJ_CS_TYPE_ELLIPSOIDAL
        for i in 0'i32 ..< proj_cs_get_axis_count(c.handle, cs):
          var name, abbrev, dir, unitName, unitAuth, unitCode: ptr ConstChar
          var factor: cdouble
          if proj_cs_get_axis_info(
            c.handle,
            cs,
            i,
            addr name,
            addr abbrev,
            addr dir,
            addr factor,
            addr unitName,
            addr unitAuth,
            addr unitCode,
          ) != 0:
            into.add Axis(
              name: cstr(name),
              abbreviation: cstr(abbrev),
              direction: cstr(dir),
              unitName: cstr(unitName),
              unitFactor: float(factor),
              angular:
                angular and dir != nil and
                cstr(dir) in ["east", "north", "west", "south"],
            )
      finally:
        proj_destroy(cs)

proc axes*(c: Crs): seq[Axis] =
  ## The axes of `c` in the order the CRS defines them: a compound CRS's
  ## horizontal axes then its vertical one. EPSG:4326 gives north, east (in
  ## degrees); a `Transformer` uses its own order (`sourceAxes`).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let a = ctx.newCrs("EPSG:4326").axes
    doAssert a.len == 2 and a[0].direction == "north" and a[1].unitName == "degree"
  let ctx = c.ctxOf
  axesOf(ctx, c.pj, result)
  ctx.clearLog()

proc name*(c: Crs): string =
  ## The CRS's name, such as "WGS 84" or "NAD83 / Texas Central (ftUS)".
  let n = proj_get_name(c.pj)
  result =
    if n == nil:
      ""
    else:
      $n

proc id*(c: Crs): string =
  ## The CRS's first identifier as "AUTHORITY:CODE", such as "EPSG:4326", or
  ## "" when it has none (a CRS read from a PROJ string or from WKT without
  ## an ID).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    doAssert ctx.newCrs("EPSG:32614").id == "EPSG:32614"
    doAssert ctx.newCrs("+proj=longlat +datum=WGS84 +type=crs").id == ""
  let auth = proj_get_id_auth_name(c.pj, 0)
  let code = proj_get_id_code(c.pj, 0)
  result =
    if auth == nil or code == nil:
      ""
    else:
      $auth & ":" & $code

proc toWkt*(c: Crs, version = wkt2019, multiline = true): string =
  ## The CRS as WKT of `version`, indented on several lines or on one. Raises
  ## `ProjError` when the CRS cannot be written in that dialect (WKT1 cannot
  ## hold every CRS that WKT2 can).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let wkt = ctx.newCrs("EPSG:4326").toWkt(multiline = false)
    doAssert wkt[0 .. 15] == "GEOGCRS[\"WGS 84\""
  let kind =
    case version
    of wkt2019: PJ_WKT2_2019
    of wkt2015: PJ_WKT2_2015
    of wkt1Gdal: PJ_WKT1_GDAL
    of wkt1Esri: PJ_WKT1_ESRI
  let ctx = c.ctxOf
  ctx.clearLog()
  var opts = allocCStringArray([if multiline: "MULTILINE=YES" else: "MULTILINE=NO"])
  let w = proj_as_wkt(ctx.handle, c.pj, kind, opts.toConst)
  deallocCStringArray(opts)
  if w == nil:
    raise failure(
      ProjError,
      "cannot write '" & c.name & "' as " & $version,
      ctx,
      proj_context_errno(ctx.handle),
    )
  ctx.clearLog()
  result = $w

proc compare(a, b: Crs, criterion: PJ_COMPARISON_CRITERION): bool =
  if a.isNil or b.isNil:
    result = a.isNil and b.isNil
  elif a.pj == b.pj:
    result = true
  else:
    let ctx = a.ctxOf
    result = proj_is_equivalent_to_with_ctx(ctx.handle, a.pj, b.pj, criterion) != 0
    ctx.clearLog()

proc `==`*(a, b: Crs): bool =
  ## True when `a` and `b` are the same CRS in every property, names and
  ## identifiers included. Two empty `Crs` are equal.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    doAssert ctx.newCrs("EPSG:4326") == ctx.newCrs("EPSG:4326")
  compare(a, b, PJ_COMP_STRICT)

proc isEquivalentTo*(a, b: Crs, ignoreAxisOrder = false): bool =
  ## True when `a` and `b` describe the same CRS for transforming coordinates,
  ## whatever their names, identifiers and units of the same size. With
  ## `ignoreAxisOrder`, a geographic CRS (or a projected CRS's base) in
  ## latitude, longitude order also equals one in longitude, latitude order.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let a = ctx.newCrs("EPSG:32614")
    let b = ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs")
    doAssert a != b
    doAssert a.isEquivalentTo(b, ignoreAxisOrder = true)
  compare(
    a,
    b,
    if ignoreAxisOrder:
      PJ_COMP_EQUIVALENT_EXCEPT_AXIS_ORDER_GEOGCRS
    else:
      PJ_COMP_EQUIVALENT,
  )

proc `$`*(c: Crs): string =
  ## The name and identifier, such as "WGS 84 (EPSG:4326)"; "(empty Crs)" for
  ## a default `Crs`.
  if c.isNil:
    result = "(empty Crs)"
  else:
    result = c.name
    let i = c.id
    if i.len > 0:
      result.add " (" & i & ")"
