## Coordinate reference systems.
##
## A `Crs` is made from an authority code ("EPSG:4326"), WKT (1 or 2) or a
## PROJ string with `+type=crs`, read with the context's embedded database.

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

proc newCrs*(ctx: ProjContext; definition: string): Crs =
  ## The CRS `definition` describes: "EPSG:nnnn" (or another authority's
  ## code), WKT, PROJ JSON, or a PROJ string with `+type=crs` such as
  ## "+proj=utm +zone=14 +datum=WGS84 +type=crs". Raises
  ## `ProjDefinitionError` when PROJ cannot read it or it is not a CRS (an
  ## operation, an ellipsoid, a datum).
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let wgs84 = ctx.newCrs("EPSG:4326")
    doAssert wgs84.name == "WGS 84"
    doAssertRaises(ProjDefinitionError):
      discard ctx.newCrs("EPSG:99999999")
  let c = ctx.state
  c.clearLog()
  let pj = proj_create(c.handle, definition.cstring)
  if pj == nil:
    raise failure(ProjDefinitionError, "cannot read CRS '" & definition & "'", c,
      proj_context_errno(c.handle))
  if proj_is_crs(pj) == 0:
    proj_destroy(pj)
    var hint = "it is not a CRS"
    if definition.contains("+proj=") and not definition.contains("+type=crs"):
      hint.add " (a PROJ string for a CRS needs +type=crs)"
    raise (ref ProjDefinitionError)(msg: "cannot read CRS '" & definition &
      "': " & hint)
  c.clearLog()
  result = toCrs(c, pj)

proc name*(c: Crs): string =
  ## The CRS's name, such as "WGS 84" or "NAD83 / Texas Central (ftUS)".
  let n = proj_get_name(c.pj)
  result = if n == nil: "" else: $n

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
  result = if auth == nil or code == nil: "" else: $auth & ":" & $code

proc toWkt*(c: Crs; version = wkt2019; multiline = true): string =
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
    raise failure(ProjError, "cannot write '" & c.name & "' as " & $version, ctx,
      proj_context_errno(ctx.handle))
  ctx.clearLog()
  result = $w

proc compare(a, b: Crs; criterion: PJ_COMPARISON_CRITERION): bool =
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

proc isEquivalentTo*(a, b: Crs; ignoreAxisOrder = false): bool =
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
  compare(a, b, if ignoreAxisOrder: PJ_COMP_EQUIVALENT_EXCEPT_AXIS_ORDER_GEOGCRS
                else: PJ_COMP_EQUIVALENT)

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
