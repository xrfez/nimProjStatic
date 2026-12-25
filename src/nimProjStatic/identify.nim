## Suggestions of EPSG codes for a CRS that carries none.

import private/[abi, abiidentify, core]
import errors

export core.Crs

type EpsgMatch* = object ## One EPSG CRS that resembles the CRS asked about.
  id*: string ## such as "EPSG:2277"
  name*: string ## the EPSG CRS's name
  confidence*: int ## PROJ's, 0..100

proc add(matches: var seq[EpsgMatch], ctx: CtxRef, pj: ptr PJ, confidence: cint) =
  # A bound CRS (a match for a CRS with +towgs84) has no identifier; its base
  # has one. A compound PROJ assembles from two parts has none at all.
  var base: ptr PJ = nil
  if proj_get_type(pj) == PJ_TYPE_BOUND_CRS:
    base = proj_get_source_crs(ctx.handle, pj)
  let named = if base != nil: base else: pj
  let auth = proj_get_id_auth_name(named, 0)
  let code = proj_get_id_code(named, 0)
  if auth != nil and code != nil:
    matches.add EpsgMatch(
      id: $auth & ":" & $code, name: $proj_get_name(named), confidence: int(confidence)
    )
  proj_destroy(base)

proc search(
    ctx: CtxRef, pj: ptr PJ, confidence: var ptr UncheckedArray[cint]
): ptr PJ_OBJ_LIST =
  # nil when PROJ refuses pj. The caller frees both lists.
  let refused = when defined(nimProjStaticRunner): failIdentify else: false
  result =
    if refused:
      nil
    else:
      proj_identify(ctx.handle, pj, "EPSG", nil, addr confidence)

proc withoutShift(ctx: CtxRef, pj: ptr PJ): ptr PJ =
  # A bound CRS's base, or a compound CRS with the bases of its bound parts;
  # nil when nothing in pj is bound. The caller destroys it. One shift deep: a
  # shift inside a base stays.
  result = nil
  let kind = proj_get_type(pj)
  if kind == PJ_TYPE_BOUND_CRS:
    result = proj_get_source_crs(ctx.handle, pj)
  elif kind == PJ_TYPE_COMPOUND_CRS:
    var parts: array[2, ptr PJ]
    var shifted = false
    for i, part in parts.mpairs:
      part = proj_crs_get_sub_crs(ctx.handle, pj, cint(i))
      let base = withoutShift(ctx, part)
      if base != nil:
        proj_destroy(part)
        part = base
        shifted = true
    if shifted:
      result =
        proj_create_compound_crs(ctx.handle, proj_get_name(pj), parts[0], parts[1])
    for part in parts:
      proj_destroy(part)

proc getEpsgMatches*(c: Crs): seq[EpsgMatch] =
  ## The EPSG CRS that PROJ's search (`proj_identify`) finds for `c`, the most
  ## confident first and equals in PROJ's order; empty when it finds none.
  ## Raises `ProjError` when the search itself fails.
  ##
  ## This only suggests: `c` is not changed, its `id` stays as it was and
  ## nothing is chosen. A projected, geographic, vertical or compound CRS made
  ## from an EPSG code gives that code.
  ##
  ## PROJ's confidence levels, in its own words:
  ## * 100: the name matches the EPSG CRS's name and both are equivalent. For
  ##   a geographic or projected CRS whose axis order the text leaves open (ESRI
  ##   WKT), the axis order is ignored.
  ## * 90: the CRS are equivalent, but the names are not exactly the same.
  ## * 70: the CRS are equivalent, but the names are not.
  ## * 25: the CRS are not equivalent, but the names are somewhat alike.
  ##
  ## PROJ gives other values too, such as 60 and 50. Whatever the level, a
  ## match can differ from `c` in units, axis order, datum or names, so check
  ## it: `isEquivalentTo` with `ignoreAxisOrder` tells whether it means the
  ## same. That flag covers latitude and longitude only, so false also comes
  ## when nothing but the order of a projected CRS's axes differs: EPSG lists
  ## north first for EPSG:3035, 31467, 2180 and 2193, ESRI WKT east first. Then
  ## compare `axes`: at 100 or 90, the same directions and units in another
  ## order are no reason to drop the match, and a `Transformer` gives the same
  ## x, y for both. For example:
  ## * UTM zone 14N of NAD83 in US survey feet gives EPSG:26914, which is in
  ##   metres, at 50.
  ## * A PROJ string with an ellipsoid and no datum can give many CRS at one
  ##   level, on different datums.
  ## * A CRS with a shift to another datum (a bound CRS) gives the code of the
  ##   CRS without that shift, and `isEquivalentTo` is false for it: the code
  ##   does not carry the shift. With `+towgs84` or WKT1's `TOWGS84` the level is
  ##   up to 100 when EPSG knows that shift, else at most 70. PROJ refuses to
  ##   search with a grid shift (`+nadgrids`): the search and its levels are then
  ##   those of the CRS without the shift. A compound CRS that PROJ refuses for a
  ##   part with such a shift is searched without any of its shifts too. Otherwise a
  ##   height with a geoid grid (`+geoidgrids`) is searched with it: alone it
  ##   gives an empty list, a compound with it gives EPSG's compound CRS at 25
  ##   at most.
  ## * A compound CRS is matched with EPSG's compound CRS only. When EPSG has
  ##   none for the pair (WGS 84 / UTM zone 14N with NAVD88 height), the result
  ##   is empty although each part has a code. A match can have another height
  ##   unit: EPSG:2277+5703 (heights in metres) gives EPSG:8781 (in feet) at 25.
  ##
  ## A deprecated EPSG CRS can be among the matches.
  runnableExamples:
    import nimProjStatic
    let ctx = newProjContext()
    let utm = ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs")
    let matches = utm.getEpsgMatches
    doAssert matches[0].id == "EPSG:32614" and matches[0].confidence == 70
    doAssert utm.id == ""
  let ctx = c.ctxOf
  ctx.clearLog()
  var confidence: ptr UncheckedArray[cint] = nil
  var list = search(ctx, c.pj, confidence)
  if list == nil:
    # PROJ refuses a bound CRS whose shift is a grid.
    let base = withoutShift(ctx, c.pj)
    if base != nil:
      list = search(ctx, base, confidence)
      proj_destroy(base)
  if list == nil:
    raise failure(
      ProjError, "cannot look for EPSG matches", ctx, proj_context_errno(ctx.handle)
    )
  try:
    for i in 0.cint ..< proj_list_get_count(list):
      var pj = proj_list_get(ctx.handle, list, i)
      when defined(nimProjStaticRunner):
        if failIdentifyRead:
          proj_destroy(pj)
          pj = nil
      if pj == nil:
        raise failure(
          ProjError, "cannot read an EPSG match", ctx, proj_context_errno(ctx.handle)
        )
      try:
        result.add(ctx, pj, confidence[i])
      finally:
        proj_destroy(pj)
  finally:
    proj_int_list_destroy(confidence)
    proj_list_destroy(list)
  ctx.clearLog()
