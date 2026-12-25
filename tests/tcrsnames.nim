## Names given to `newCrs` (crs.nim: `checkName`). Which guard each test holds:
## - The whole-name test: a text that is a whole name is read, as "SIRGAS" and
##   "Web Mercator" are; guard: the `found(..., approximate = 0).len == 0` test in
##   `checkName`.
## - The code, URN, URL, WKT and PROJ JSON texts: no part of a name, so read; guard:
##   the `part in name` test in `checkName`.
## - The candidates test refuses a part of the name PROJ found: "Pulkovo", "Beijing",
##   "Pulkovo + EGM2008 height", "PUL koVo". Guard: `checkName` itself.
## - The trailing blank stays: "SIRGAS " is refused. Guard: `trailing = false` in
##   the `strip` of `newCrs`.
## - The blanks of each part of "A + B" stay: "SWEREF99  + EGM2008 height" (two
##   blanks) is refused. Guard: the parts are not stripped, in `newCrs`.
## - The blanks before the text are taken off: the blank-prefix tests,
##   " SIRGAS", "\tPulkovo" and the same through newTransformer. Guard: `leading = true`
##   in the `strip` of `newCrs`.
## - Only the bytes before the first NUL are checked: "Pulkovo\0:4200".
## - PROJ's own reason is kept when it found no CRS or could not choose one.

import std/[strutils, unittest]
import nimProjStatic

suite "CRS names and definitions":
  let ctx = newProjContext()

  test "whole names, alternatives and spellings PROJ recognises":
    for (text, id) in [
      ("wgs 84/utm zone 14n", "EPSG:32614"),
      ("WGS_1984_UTM_Zone_14N", "EPSG:32614"),
      ("Web Mercator", "EPSG:3857"),
      ("SWEREF99", "EPSG:4619"),
      ("SIRGAS", "EPSG:4170"),
      ("JGD2011", "EPSG:6668"),
      ("Graciosa", "EPSG:4183"),
      ("WGS-84", "EPSG:4326"),
      ("DGN-95 / UTM zone 47N", "EPSG:23867"),
      ("NAD83 + UTM zone 14N", "EPSG:26914"),
      ("Ukraine", "EPSG:5561"), # A part of an alternative name can still match.
    ]:
      check ctx.newCrs(text).id == id

  test "the trailing space belongs to the vertical CRS's alternative name":
    check ctx.newCrs("WGS 84 + SVS2000/Trst ").name == "WGS 84 + SVS2000 height"

  test "blanks before the text do not change how a whole name is read":
    for prefix in [" ", "\t", "\r", "\n", " \t\r\n"]:
      for text in ["SIRGAS", "SWEREF99", "SWEREF99 + EGM2008 height"]:
        check ctx.newCrs(prefix & text).name == ctx.newCrs(text).name

  test "blanks before a part of a name are refused, and the text is quoted as given":
    for prefix in ["\t", "\r", "\n", " \t"]:
      let text = prefix & "Pulkovo"
      try:
        discard ctx.newCrs(text)
        checkpoint "accepted " & text.escape
        fail()
      except ProjDefinitionError as e:
        check "name is not whole" in e.msg
        check "'" & text & "'" in e.msg

  test "codes, URN, URL, WKT without quotes and a PROJ string":
    check ctx.newCrs("EPSG:2277+5703").name ==
      "NAD83 / Texas Central (ftUS) + NAVD88 height"
    check ctx.newCrs("OGC:CRS84").id == "OGC:CRS84"
    check ctx.newCrs("urn:ogc:def:crs:EPSG::4326").id == "EPSG:4326"
    check ctx.newCrs("http://www.opengis.net/def/crs/EPSG/0/4326").id == "EPSG:4326"
    check ctx.newCrs("+proj=longlat +datum=WGS84 +type=crs").axes.len == 2
    check ctx.newCrs("LOCAL_CS[x]").name == "x"

  test "PROJ JSON":
    let crs = ctx.newCrs(
      """
      {"type":"GeographicCRS","name":"Custom WGS 84",
       "datum":{"type":"GeodeticReferenceFrame","name":"WGS 84",
         "ellipsoid":{"name":"WGS 84","semi_major_axis":6378137,
           "inverse_flattening":298.257223563}},
       "coordinate_system":{"subtype":"ellipsoidal","axis":[
         {"name":"Latitude","abbreviation":"Lat","direction":"north","unit":"degree"},
         {"name":"Longitude","abbreviation":"Lon","direction":"east","unit":"degree"}]}}
    """
    )
    check crs.name == "Custom WGS 84"

  test "a part of the name found gives up to five candidates with codes":
    for (text, candidate) in [
      ("Pulkovo", "Pulkovo 1995 (EPSG:4200)"),
      ("PUL koVo", "Pulkovo 1995 (EPSG:4200)"),
      ("Pulkovo\0:4200", "Pulkovo 1995 (EPSG:4200)"),
      ("Beijing", "New Beijing (EPSG:4555)"),
      ("Pseudo-Mercator", "WGS 84 / Pseudo-Mercator (EPSG:3857)"),
      ("Pulkovo + EGM2008 height", "Pulkovo 1995 (EPSG:4200)"),
      ("NAD27 + NAVD88", "NAVD88 height (EPSG:5703)"),
      ("NAD83(HARN) + NAVD88 heigh", "NAD83(HARN) + NAVD88 height (EPSG:5499)"),
      ("SIRGAS ", "SIRGAS 1995 (EPSG:4170)"),
      ("SWEREF99  + EGM2008 height", "ETRS89-SWE [SWEREF 99] (EPSG:4619)"),
    ]:
      try:
        let crs = ctx.newCrs(text)
        checkpoint "accepted " & text & " as " & $crs
        fail()
      except ProjDefinitionError as e:
        check "name is not whole" in e.msg
        check candidate in e.msg
        check e.msg.splitLines.len <= 6

  test "PROJ's reason stays when it found no CRS or could not choose":
    for (text, reason) in [
      ("EPSG:99999999", "crs not found"),
      ("no such system anywhere", "unknown name"),
      ("EPSG:4326 ", "unknown name"),
      (" Texas Central ", "several objects matching this name"),
    ]:
      try:
        discard ctx.newCrs(text)
        checkpoint "accepted " & text
        fail()
      except ProjDefinitionError as e:
        check reason in e.msg
        check e.code != 0

  test "both text arguments of newTransformer use the same rule":
    let t = ctx.newTransformer("WGS-84", "Web Mercator")
    check t.source.id == "EPSG:4326"
    check t.target.id == "EPSG:3857"
    expect ProjDefinitionError:
      discard ctx.newTransformer("Pulkovo", "EPSG:4326")
    expect ProjDefinitionError:
      discard newTransformer(ctx, "EPSG:4326", "Pulkovo")

  test "blanks before a text of newTransformer are taken off as in newCrs":
    let t = ctx.newTransformer(" WGS-84", "\tWeb Mercator")
    check t.source.id == "EPSG:4326"
    check t.target.id == "EPSG:3857"
    expect ProjDefinitionError:
      discard ctx.newTransformer("\tPulkovo", "EPSG:4326")
    expect ProjDefinitionError:
      discard newTransformer(ctx, "EPSG:4326", "\rPulkovo")
