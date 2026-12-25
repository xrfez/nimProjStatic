## What a `Crs` tells about itself (`kind`, `area`, `areaName`, `unitName`,
## `deprecated`, `ellipsoid`) and its PROJ string and PROJ JSON.
##
## Seen to fail, each alone: `kind` or `statedUsage` reading a bound CRS
## instead of its base; `statedUsage` not going on to a compound CRS's
## horizontal part, or going on when the compound states its own area;
## `ellipsoid` or `toProjString` not raising on PROJ's nil; `toProjJson`
## ignoring `multiline`; `deprecated` giving only PROJ's flag of the object,
## asking the database without a code, giving false for a code it does not
## hold, or reading a bound CRS instead of its base; `clearLog` leaving PROJ's
## error number after a lookup that found nothing; `unbound` stopping after one
## shift.

import std/[json, monotimes, options, strutils, times, typedthreads, unittest]
import nimProjStatic

const
  engineering = """ENGCRS["site", EDATUM["peg"], CS[Cartesian,2], AXIS["x",east],
    AXIS["y",north], LENGTHUNIT["metre",1]]"""
  derivedProjected = """DERIVEDPROJCRS["local",
    BASEPROJCRS["WGS 84 / UTM zone 14N",
      BASEGEOGCRS["WGS 84", DATUM["World Geodetic System 1984",
        ELLIPSOID["WGS 84",6378137,298.257223563]]],
      CONVERSION["UTM zone 14N", METHOD["Transverse Mercator",ID["EPSG",9807]],
        PARAMETER["Latitude of natural origin",0],
        PARAMETER["Longitude of natural origin",-99],
        PARAMETER["Scale factor at natural origin",0.9996],
        PARAMETER["False easting",500000], PARAMETER["False northing",0]]],
    DERIVINGCONVERSION["shift", METHOD["Affine parametric transformation",
      ID["EPSG",9624]],
      PARAMETER["A0",10], PARAMETER["A1",1], PARAMETER["A2",0],
      PARAMETER["B0",20], PARAMETER["B1",0], PARAMETER["B2",1]],
    CS[Cartesian,2], AXIS["x",east], AXIS["y",north], LENGTHUNIT["metre",1]]"""

proc withoutId(json: string): string =
  var j = parseJson(json)
  if j.hasKey("id"):
    j.delete("id")
  $j

proc bound(c: Crs, wgs84: Crs): string =
  ## WKT of `c` with a null shift to WGS 84.
  "BOUNDCRS[SOURCECRS[" & c.toWkt(multiline = false) & "],TARGETCRS[" &
    wgs84.toWkt(multiline = false) &
    "],ABRIDGEDTRANSFORMATION[\"null\",METHOD[\"Geocentric translations " &
    "(geog2D domain)\",ID[\"EPSG\",9603]]," &
    "PARAMETER[\"X-axis translation\",1],PARAMETER[\"Y-axis translation\",2]," &
    "PARAMETER[\"Z-axis translation\",3]]]"

func near(a, b: Ellipsoid): bool =
  # WKT holds 15 digits.
  a.name == b.name and a.semiMajor == b.semiMajor and
    abs(a.inverseFlattening - b.inverseFlattening) < 1e-9

template facts(c: Crs): untyped =
  (c.kind, c.area, c.areaName, c.unitName, c.deprecated)

type Foreign = object
  crs: ptr Crs
  refused: int

proc useForeign(f: ptr Foreign) {.thread.} =
  template refuses(call: untyped) =
    try:
      discard call
    except ProjThreadError:
      inc f.refused

  refuses f.crs[].kind
  refuses f.crs[].area
  refuses f.crs[].areaName
  refuses f.crs[].unitName
  refuses f.crs[].deprecated
  refuses f.crs[].ellipsoid
  refuses f.crs[].toProjString
  refuses f.crs[].toProjJson

suite "what a Crs tells":
  let ctx = newProjContext()

  test "as the catalogue says, for every EPSG entry":
    let start = getMonoTime()
    let all = ctx.crsCatalog(kinds = {}, deprecated = true)
    check all.len > 7500
    var several = 0
    var other: seq[string]
    for info in all:
      let c = ctx.newCrs(info.id)
      if c.deprecated != info.deprecated:
        other.add info.id & " deprecated"
      if c.kind != info.kind:
        other.add info.id & " kind"
      if c.area != info.area or c.areaName != info.areaName:
        # The list may give another of several stated areas.
        let j = parseJson(c.toProjJson)
        var names: seq[string]
        for u in j{"usages"}.getElems:
          names.add u{"area"}.getStr
        if names.len > 1:
          inc several
          check info.areaName in names
          check c.areaName == names[0]
        else:
          if c.area != info.area:
            other.add info.id & " area"
          if c.areaName != info.areaName:
            other.add info.id & " areaName"
    # PROJ shortens the World of EPSG:4326 to "World.", and its list calls the
    # retired EPSG:8449 two-dimensional.
    check other == @["EPSG:4326 areaName", "EPSG:8449 kind"]
    check several > 0
    echo "  ",
      all.len,
      " CRS, ",
      several,
      " with several areas, ",
      (getMonoTime() - start).inMilliseconds,
      " ms"

  test "known values":
    check ctx.newCrs("EPSG:2277").unitName == "US survey foot"
    check ctx.newCrs("EPSG:4326").ellipsoid ==
      Ellipsoid(name: "WGS 84", semiMajor: 6378137, inverseFlattening: 298.257223563)
    let ntf = ctx.newCrs("EPSG:27572").ellipsoid
    check ntf.name == "Clarke 1880 (IGN)"
    check ntf.semiMajor == 6378249.2
    check abs(ntf.inverseFlattening - 293.466021293627) < 1e-9
    let sphere = ctx.newCrs("+proj=longlat +R=6371000 +type=crs").ellipsoid
    check sphere.semiMajor == 6371000 and sphere.inverseFlattening == 0
    # The first of two stated areas.
    check ctx.newCrs("EPSG:3021").area.get.west == 13.66

  test "every kind, from a code, WKT, PROJ JSON and a PROJ string":
    let cases = [
      ("EPSG:4326", "+proj=longlat +datum=WGS84 +type=crs", ckGeographic2D, "degree"),
      ("EPSG:4979", "", ckGeographic3D, "degree"),
      ("EPSG:4978", "+proj=geocent +datum=WGS84 +type=crs", ckGeocentric, "metre"),
      ("EPSG:32614", "+proj=utm +zone=14 +datum=WGS84 +type=crs", ckProjected, "metre"),
      ("EPSG:5703", "", ckVertical, "metre"),
      (
        "EPSG:9707", "+proj=longlat +datum=WGS84 +geoidgrids=egm96_15.gtx +type=crs",
        ckCompound, "degree",
      ),
      (engineering, "", ckOther, "metre"),
      (derivedProjected, "", ckOther, "metre"),
      (
        "",
        "+proj=ob_tran +o_proj=longlat +o_lat_p=45 +o_lon_p=0 +datum=WGS84 +type=crs",
        ckGeographic2D, "degree",
      ),
      (
        "", "+proj=utm +zone=14 +ellps=WGS84 +towgs84=1,2,3 +type=crs", ckProjected,
        "metre",
      ),
    ]
    for (code, text, kind, unit) in cases:
      var made: seq[Crs]
      if code.len > 0:
        let c = ctx.newCrs(code)
        let json = ctx.newCrs(c.toProjJson.withoutId)
        check json.id == ""
        let wkt = ctx.newCrs(json.toWkt)
        check facts(json) == facts(c)
        check facts(wkt) == facts(c)
        made.add [c, json, wkt]
      if text.len > 0:
        let s = ctx.newCrs(text)
        made.add [s, ctx.newCrs(s.toProjJson), ctx.newCrs(s.toWkt)]
      for c in made:
        check c.kind == kind
        check c.unitName == unit
        check ctx.newCrs(c.toProjJson).isEquivalentTo(c)
        if kind == ckVertical or code == engineering:
          expect ProjError:
            discard c.ellipsoid
        else:
          check c.ellipsoid.semiMajor > 6e6

  test "a bound CRS gives its base CRS's facts":
    let wgs84 = ctx.newCrs("EPSG:4326")
    for code in ["EPSG:4267", "EPSG:32614", "EPSG:2277", "EPSG:2008"]:
      let base = ctx.newCrs(code)
      let c = ctx.newCrs(bound(base, wgs84))
      check "BOUNDCRS" in c.toWkt
      check facts(c) == facts(base)
      check near(c.ellipsoid, base.ellipsoid)
      check "+towgs84=1,2,3" in c.toProjString
      check parseJson(c.toProjJson)["type"].getStr == "BoundCRS"

  test "a bound CRS of a bound CRS gives the innermost base's facts":
    let base = ctx.newCrs("EPSG:2008")
    let inner = ctx.newCrs(bound(base, ctx.newCrs("EPSG:4326")))
    # Only PROJ JSON holds one in the other. PROJ writes the innermost without
    # its area, so it is put back.
    var j = parseJson(inner.toProjJson)
    j["source_crs"] = parseJson(inner.toProjJson)
    j["source_crs"]["source_crs"] = parseJson(base.toProjJson)
    let c = ctx.newCrs($j)
    check parseJson(c.toProjJson)["source_crs"]["type"].getStr == "BoundCRS"
    check facts(c) == facts(base)
    check c.deprecated
    check near(c.ellipsoid, base.ellipsoid)

  test "a retired code stays retired through WKT2 and PROJ JSON":
    let start = getMonoTime()
    var n = 0
    var lost: seq[string]
    for info in ctx.crsCatalog(kinds = {}, deprecated = true):
      if info.deprecated:
        inc n
        let c = ctx.newCrs(info.id)
        for text in [c.toWkt, c.toWkt(wkt2015), c.toProjJson]:
          let back = ctx.newCrs(text)
          if back.id != info.id or not back.deprecated:
            lost.add info.id
    check n > 500
    check lost.len == 0
    check not ctx.newCrs(ctx.newCrs("EPSG:2277").toWkt).deprecated
    echo "  ", n, " retired, ", (getMonoTime() - start).inMilliseconds, " ms"

  test "deprecated without a code the database holds":
    # PROJ marks a retired CRS in the name it writes to WKT1.
    let wkt1 = ctx.newCrs("EPSG:2008").toWkt(wkt1Gdal, multiline = false)
    check "(deprecated)" in wkt1
    const id = "AUTHORITY[\"EPSG\",\"2008\"]"
    let unknown = ctx.newCrs(wkt1.replace(id, "AUTHORITY[\"EPSG\",\"999999\"]"))
    check unknown.id == "EPSG:999999"
    check unknown.deprecated
    let unknown2 = ctx.newCrs(unknown.toWkt)
    check unknown2.id == "EPSG:999999"
    check not unknown2.deprecated
    let uncoded = ctx.newCrs(wkt1.replace("," & id, ""))
    check uncoded.id == ""
    check uncoded.deprecated
    check not ctx.newCrs(ctx.newCrs("EPSG:2008").toProjJson.withoutId).deprecated
    check not ctx.newCrs("EPSG:2008+5703").deprecated

  test "deprecated without a code leaves no error number behind":
    proc codeOfError(ask: bool): int =
      let own = newProjContext()
      let c = own.newCrs("+proj=longlat +datum=WGS84 +type=crs")
      if ask:
        check not c.deprecated
      try:
        discard own.newCrs("EPSG:99999999")
      except ProjDefinitionError as e:
        result = e.code

    check codeOfError(ask = true) == codeOfError(ask = false)

  test "deprecated of a code the database does not hold leaves no error number behind":
    const id = "AUTHORITY[\"EPSG\",\"2008\"]"
    let wkt1 = ctx.newCrs("EPSG:2008").toWkt(wkt1Gdal, multiline = false)
    proc codeOfError(ask: bool): int =
      let own = newProjContext()
      let unknown = own.newCrs(wkt1.replace(id, "AUTHORITY[\"EPSG\",\"999999\"]"))
      if ask:
        check unknown.deprecated
      try:
        discard own.newCrs("garbage text")
      except ProjDefinitionError as e:
        result = e.code

    check codeOfError(ask = true) == codeOfError(ask = false)
    check codeOfError(ask = false) != 0

  test "a compound CRS's area is its horizontal part's when it states none":
    let c = ctx.newCrs("EPSG:2277+5703")
    let horizontal = ctx.newCrs("EPSG:2277")
    check c.area == horizontal.area
    check c.areaName == horizontal.areaName
    check c.area != ctx.newCrs("EPSG:5703").area
    check c.ellipsoid == horizontal.ellipsoid
    check ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs").area.isNone
    check ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs").areaName == ""

  test "PROJ JSON reads back, for a tenth of the EPSG CRS":
    var i, n = 0
    for info in ctx.crsCatalog(kinds = {}, deprecated = true):
      if i mod 10 == 0:
        let c = ctx.newCrs(info.id)
        let text = c.toProjJson(multiline = false)
        check '\n' notin text
        check ctx.newCrs(text).isEquivalentTo(c)
        inc n
      inc i
    check n > 700
    check '\n' in ctx.newCrs("EPSG:4326").toProjJson

  test "PROJ strings of the projected EPSG CRS":
    var total, lostDatum, lostAxes, unwritten = 0
    for info in ctx.crsCatalog(kinds = {ckProjected}):
      inc total
      let c = ctx.newCrs(info.id)
      var text = ""
      try:
        text = c.toProjString
      except ProjError:
        inc unwritten
        continue
      check "+type=crs" in text
      if not ctx.newCrs(text).isEquivalentTo(c, ignoreAxisOrder = true):
        if "+datum=" in text:
          # The datum is kept: what differs is the order or sense of the axes.
          let a = c.axes
          check a[0].direction != "east" or a[1].direction != "north"
          inc lostAxes
        else:
          inc lostDatum
    check lostDatum > total div 2
    check lostAxes < 20 and unwritten < 40
    echo "  ",
      total, " projected: ", lostDatum, " differ without +datum, ", lostAxes,
      " differ in axes, ", unwritten, " have no string"

  test "what newCrs reads in place of what a PROJ string loses":
    proc back(id: string): Crs =
      ctx.newCrs(ctx.newCrs(id).toProjString)

    proc directions(c: Crs): seq[string] =
      for a in c.axes:
        result.add a.direction

    check directions(ctx.newCrs("EPSG:8044")) == @["south", "west"]
    check directions(back("EPSG:8044")) == @["east", "north"]
    check directions(back("EPSG:2065")) == @["south", "west"]
    check directions(back("EPSG:2193")) == @["east", "north"]
    var grads: seq[string]
    for info in ctx.crsCatalog(kinds = {ckGeographic2D}, deprecated = true):
      if ctx.newCrs(info.id).unitName == "grad":
        grads.add info.id
        check back(info.id).unitName == "degree"
    check "EPSG:4807" in grads
    check directions(ctx.newCrs("EPSG:9289")) == @["north", "east", "down"]
    check directions(back("EPSG:9289")) == @["east", "north", "up"]
    var n = 0
    for info in ctx.crsCatalog(kinds = {ckGeographic3D}):
      inc n
      check back(info.id).kind == ckGeographic2D
    check n > 200

  test "what has no PROJ string, or one newCrs cannot read":
    expect ProjError:
      discard ctx.newCrs(engineering).toProjString
    let height = ctx.newCrs("EPSG:5703").toProjString
    expect ProjDefinitionError:
      discard ctx.newCrs(height)

  test "an empty Crs is a programming error":
    var c: Crs
    expect AssertionDefect:
      discard c.kind
    expect AssertionDefect:
      discard c.area
    expect AssertionDefect:
      discard c.areaName
    expect AssertionDefect:
      discard c.unitName
    expect AssertionDefect:
      discard c.deprecated
    expect AssertionDefect:
      discard c.ellipsoid
    expect AssertionDefect:
      discard c.toProjString
    expect AssertionDefect:
      discard c.toProjJson

  test "another thread is refused":
    var c = ctx.newCrs("EPSG:4326")
    var f = Foreign(crs: addr c)
    var thread: Thread[ptr Foreign]
    createThread(thread, useForeign, addr f)
    joinThread(thread)
    check f.refused == 8
