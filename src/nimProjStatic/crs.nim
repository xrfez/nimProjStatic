## Coordinate reference systems.
##
## A `Crs` is made from an authority code ("EPSG:4326"), WKT (1 or 2), PROJ
## JSON, a PROJ string with `+type=crs` or a name ("WGS 84"), read with
## the context's embedded database.

import std/[options, strutils]
import private/[abi, box, core]
import errors, context

export core.Crs, core.CrsKind, core.isNil, box.LonLatBox

type
  WktVersion* = enum
    ## The WKT dialects `toWkt` writes.
    wkt2019 ## WKT2:2019 (ISO 19162:2019)
    wkt2015 ## WKT2:2015 (ISO 19162:2015)
    wkt1Gdal ## WKT1 as GDAL writes it
    wkt1Esri ## WKT1 as ESRI writes it

  Ellipsoid* = object ## The ellipsoid a CRS's latitudes and heights refer to.
    name*: string ## such as "WGS 84" or "Clarke 1880 (IGN)"
    semiMajor*: float ## the equatorial radius in metres
    inverseFlattening*: float ## 1/f; 0 for a sphere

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

func epsgHint(definition: string): string =
  # +units=m on an init code names another CRS (EPSG:2277 is US survey feet).
  # Hint only for digits, or init=epsg:N plus type=crs and no_defs.
  # PROJ's old form drops spaces around '=' and a leading '+'.
  let text = definition.strip
  if text.len > 0 and text.allCharsInSet(Digits):
    result = "; write \"EPSG:" & text & "\""
  else:
    var parts: seq[string] = @[]
    var word = ""
    for raw in text.splitWhitespace:
      if word.len == 0:
        word = raw
      elif word[^1] == '=' or raw[0] == '=':
        word.add raw
      else:
        parts.add word
        word = raw
    if word.len > 0:
      parts.add word
    var code = ""
    var plain = true
    for part in parts:
      var key = part
      if key.len > 0 and key[0] == '+':
        key = key.substr(1)
      let eq = key.find('=')
      if eq < 0:
        if cmpIgnoreCase(key, "no_defs") != 0:
          plain = false
      else:
        let name = key.substr(0, eq - 1)
        let value = key.substr(eq + 1)
        if cmpIgnoreCase(name, "init") == 0:
          let colon = value.find(':')
          if code.len != 0 or colon < 1:
            plain = false
          elif cmpIgnoreCase(value.substr(0, colon - 1), "epsg") != 0:
            plain = false
          else:
            let digits = value.substr(colon + 1)
            if digits.len == 0:
              plain = false
            elif not digits.allCharsInSet(Digits):
              plain = false
            else:
              code = digits
        elif cmpIgnoreCase(name, "type") != 0 or cmpIgnoreCase(value, "crs") != 0:
          plain = false
    if plain and code.len > 0:
      result = "; write \"EPSG:" & code & "\""

proc newCrs*(ctx: ProjContext, definition: string): Crs =
  ## Reads an authority code ("EPSG:4326", "OGC:CRS84"), a compound code
  ## ("EPSG:2277+5703"), a URN ("urn:ogc:def:crs:EPSG::4326"), an OGC URL,
  ## WKT, PROJ JSON, a PROJ string with `+type=crs`, a name or an alternative
  ## name. "A + B" joins two names.
  ##
  ## Raises `ProjDefinitionError` if PROJ cannot read the text or it describes
  ## something other than a CRS. When the text is only digits, or
  ## `init=epsg:N` (a leading `+` is optional) and nothing else but `type=crs`
  ## and `no_defs`, the error ends with `write "EPSG:N"`. Any other parameter
  ## leaves PROJ's reason. If the text is only part of the name found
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
    let err = failure(ProjDefinitionError, what, c, proj_context_errno(c.handle))
    err.msg.add epsgHint(definition)
    raise err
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

proc unbound(c: Crs): Crs =
  # A bound CRS's base, through every shift when that is bound too; else c.
  let ctx = c.ctxOf
  result = c
  while proj_get_type(result.pj) == PJ_TYPE_BOUND_CRS:
    let base = proj_get_source_crs(ctx.handle, result.pj)
    if base == nil:
      break
    result = toCrs(ctx, base)
  ctx.clearLog()

proc kind*(c: Crs): CrsKind =
  ## What sort of CRS `c` is. A derived geographic CRS counts as geographic;
  ## engineering, derived projected and temporal ones are `ckOther`.
  ##
  ## `kind`, `area`, `areaName`, `unitName`, `deprecated` and `ellipsoid` of a
  ## bound CRS (one with a datum shift, such as `+towgs84`) are those of its
  ## base CRS, as `axes` gives them; `toWkt`, `toProjJson` and `toProjString`
  ## write the bound CRS, shift included.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    doAssert ctx.newCrs("EPSG:4326").kind == ckGeographic2D
    doAssert ctx.newCrs("EPSG:2277").kind == ckProjected
  kindOf(proj_get_type(unbound(c).pj))

proc statedUsage(c: Crs): tuple[area: Option[LonLatBox], name: string] =
  # The first usage of c; a compound CRS without one has its horizontal part's.
  let ctx = c.ctxOf
  let base = unbound(c)
  var name: ptr ConstChar = nil
  result.area = statedArea(ctx, base.pj, 0, addr name)
  result.name = cstr(name)
  if result.area.isNone and result.name.len == 0 and
      proj_get_type(base.pj) == PJ_TYPE_COMPOUND_CRS:
    let sub = proj_crs_get_sub_crs(ctx.handle, base.pj, 0)
    if sub != nil:
      result = statedUsage(toCrs(ctx, sub))
  ctx.clearLog()

proc area*(c: Crs): Option[LonLatBox] =
  ## The area of use of `c`; none when it states none (a CRS from a PROJ
  ## string, or WKT without one). A compound CRS that states none itself gives
  ## its horizontal part's. Of a CRS that states several areas (EPSG:3021 has
  ## two), this is the first, which may not be the one in its `CrsInfo`; a
  ## `Transformer` judges points by all of them.
  runnableExamples:
    import std/options
    import nimProjStatic
    let ctx = newProjContext()
    let a = ctx.newCrs("EPSG:2277").area.get
    doAssert a.west < -99.5 and a.east > -99.5
  statedUsage(c).area

proc areaName*(c: Crs): string =
  ## The area of use in words, such as "World."; "" when none. It belongs to
  ## the same area as `area`. For EPSG:4326, `CrsInfo.areaName` lists the
  ## countries instead.
  statedUsage(c).name

proc unitName*(c: Crs): string =
  ## The unit of the first axis in `axes`, such as "US survey foot", "metre" or
  ## "degree"; "" when the CRS has no axis.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    doAssert ctx.newCrs("EPSG:2277").unitName == "US survey foot"
  let a = c.axes
  result =
    if a.len > 0:
      a[0].unitName
    else:
      ""

proc deprecated*(c: Crs): bool =
  ## True when the database has retired the code `c` carries (its `id`), whatever
  ## `c` was read from. For a CRS without a code, or with one the database does
  ## not hold, false says nothing: "EPSG:2008+5703" has no code of its own and is
  ## false, though EPSG:2008 is retired. Such a CRS is true only when read from
  ## WKT whose name ends in "(deprecated)".
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let retired = ctx.newCrs("EPSG:2008")
    doAssert retired.deprecated
    doAssert ctx.newCrs(retired.toWkt).deprecated
  let ctx = c.ctxOf
  let base = unbound(c)
  # The object's own flag is lost in WKT2 and PROJ JSON.
  result = proj_is_deprecated(base.pj) != 0
  let auth = proj_get_id_auth_name(base.pj, 0)
  let code = proj_get_id_code(base.pj, 0)
  if auth != nil and code != nil:
    let entry = proj_create_from_database(
      ctx.handle, auth, code, PJ_CATEGORY_CRS, 0, nil.ConstCStringArray
    )
    if entry != nil:
      result = proj_is_deprecated(entry) != 0
      proj_destroy(entry)
  ctx.clearLog()

proc ellipsoid*(c: Crs): Ellipsoid =
  ## The ellipsoid of `c`: that of its geodetic CRS (a projected CRS's base, a
  ## compound CRS's horizontal part). Raises `ProjError` when it has none (a
  ## vertical or an engineering CRS).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let e = ctx.newCrs("EPSG:4326").ellipsoid
    doAssert e.name == "WGS 84" and e.semiMajor == 6378137.0
    doAssertRaises(ProjError):
      discard ctx.newCrs("EPSG:5703").ellipsoid
  let ctx = c.ctxOf
  ctx.clearLog()
  # PROJ goes to a bound CRS's base and a compound CRS's horizontal part itself.
  let e = proj_get_ellipsoid(ctx.handle, c.pj)
  if e == nil:
    raise failure(
      ProjError,
      "'" & c.name & "' has no ellipsoid",
      ctx,
      proj_context_errno(ctx.handle),
    )
  var semiMajor, inverseFlattening: cdouble
  # Fails only for an object that is not an ellipsoid.
  discard proj_ellipsoid_get_parameters(
    ctx.handle, e, addr semiMajor, nil, nil, addr inverseFlattening
  )
  result = Ellipsoid(
    name: cstr(proj_get_name(e)),
    semiMajor: float(semiMajor),
    inverseFlattening: float(inverseFlattening),
  )
  proj_destroy(e)
  ctx.clearLog()

proc toProjString*(c: Crs): string =
  ## The CRS as a PROJ string with `+type=crs`. Raises `ProjError` when PROJ
  ## cannot write one (an engineering CRS, or a map projection PROJ strings
  ## have no form for).
  ##
  ## A PROJ string loses much: the CRS's name and code, the datum's name and
  ## often the datum itself (only the ellipsoid is left), the area of use, and a
  ## vertical datum without a geoid grid. `newCrs` reads what is lost as PROJ's
  ## default, and does not say so:
  ## - the order of the axes, and sometimes their direction: north, east becomes
  ##   east, north, and so does south, west in EPSG:8044, while EPSG:2065 keeps
  ##   its own (the string says `+axis=`);
  ## - the angular unit: a geographic CRS in grads (EPSG:4807) becomes one in
  ##   degrees;
  ## - the ellipsoidal height: a 3D geographic CRS (EPSG:4979) becomes 2D;
  ## - the sense of a depth: it becomes a height (EPSG:9289).
  ##
  ## So the CRS read back need not be `isEquivalentTo` this one, even with
  ## `ignoreAxisOrder` (which does not cover a projected CRS's own axis order).
  ## A vertical CRS's string may be one that `newCrs` refuses. Use it for
  ## programs that take nothing else; to keep or hand on a CRS use `toWkt` or
  ## `toProjJson`.
  runnableExamples:
    import std/strutils
    import nimProjStatic
    let ctx = newProjContext()
    let s = ctx.newCrs("EPSG:32614").toProjString
    doAssert "+proj=utm +zone=14" in s and "+type=crs" in s
  let ctx = c.ctxOf
  ctx.clearLog()
  let s = proj_as_proj_string(ctx.handle, c.pj, PJ_PROJ_4, nil.ConstCStringArray)
  if s == nil:
    raise failure(
      ProjError,
      "cannot write '" & c.name & "' as a PROJ string",
      ctx,
      proj_context_errno(ctx.handle),
    )
  ctx.clearLog()
  result = $s

proc toProjJson*(c: Crs, multiline = true): string =
  ## The CRS as PROJ JSON, indented on several lines or on one; `newCrs` reads
  ## it back. Raises `ProjError` when PROJ cannot write it.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let a = ctx.newCrs("EPSG:4326")
    doAssert ctx.newCrs(a.toProjJson(multiline = false)).isEquivalentTo(a)
  let ctx = c.ctxOf
  ctx.clearLog()
  var opts = allocCStringArray([if multiline: "MULTILINE=YES" else: "MULTILINE=NO"])
  let j = proj_as_projjson(ctx.handle, c.pj, opts.toConst)
  deallocCStringArray(opts)
  if j == nil:
    raise failure(
      ProjError,
      "cannot write '" & c.name & "' as PROJ JSON",
      ctx,
      proj_context_errno(ctx.handle),
    )
  ctx.clearLog()
  result = $j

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
