# Coordinates are x = east, y = north (and z = up) in degrees or the CRS's
# own linear unit; a CRS for which that would be false is refused unless
# asked for.
#
# The negative scale factor: seen to fail with the check in checkAxes removed
# (every "refused" below), with each of negativeScale's ways to the
# projection removed (compound and bound: horizontal; derived: the base CRS),
# and with either half of its condition removed (`value < 0`, the parameter's
# name: the last test, by CRS with a negative longitude of origin or false
# northing).
#
# What the message advises: seen to fail with the message as it was for every
# method, with isTransverseMercator always true, with its code and its name
# removed one at a time, and with the false easting and northing not asked.

import std/[math, strutils, unittest]
import nimProjStatic

const negative = "its scale factor is negative, so x runs west and y south"

suite "axes":
  let ctx = newProjContext()

  test "a CRS's own axes":
    let a = ctx.newCrs("EPSG:4326").axes
    check a.len == 2
    check a[0].direction == "north" and a[1].direction == "east"
    check a[0].angular and a[0].unitName == "degree"
    check abs(a[0].unitFactor - PI / 180) < 1e-15
    let b = ctx.newCrs("EPSG:2277").axes
    check b[0].direction == "east" and not b[0].angular
    check b[0].unitName == "US survey foot"
    let c = ctx.newCrs("EPSG:9518").axes # compound: horizontal, then height
    check c.len == 3 and c[2].direction == "up"

  test "northing-first CRS come out easting first":
    # EPSG:2180 (Poland) and EPSG:3035 (LAEA Europe) define northing first.
    for code in ["EPSG:2180", "EPSG:3035"]:
      check ctx.newCrs(code).axes[0].direction == "north"
    let pl = ctx.newTransformer("EPSG:4326", "EPSG:2180")
    check pl.targetAxes[0].direction == "east"
    let p = pl.transform(Coord(x: 19.0, y: 52.0)) # on the central meridian
    check abs(p.x - 500_000.0) < 1e-6
    let eu = ctx.newTransformer("EPSG:4326", "EPSG:3035")
    let q = eu.transform(Coord(x: 10.0, y: 52.0)) # the projection's centre
    check abs(q.x - 4_321_000.0) < 1e-6 and abs(q.y - 3_210_000.0) < 1e-6

  test "south- and west-oriented, or grads: refused unless asked for":
    for (source, target, what) in [
      ("EPSG:4326", "EPSG:2065", "east, north"), ("EPSG:4807", "EPSG:4326", "grad")
    ]:
      try:
        discard ctx.newTransformer(source, target)
        checkpoint source & " -> " & target & " accepted"
        fail()
      except ProjAxisError as e:
        check what in e.msg
        check "allowOtherAxes" in e.msg
    # Krovak East North (EPSG:5514) is the same projection, east and north.
    let en = ctx.newTransformer("EPSG:4326", "EPSG:5514")
    let p = en.transform(Coord(x: 14.4, y: 50.1)) # Prague
    check p.x < 0 and p.y < 0 # its east and north are negative there
    # Asked for, the coordinates are in the axes the transformer reports.
    let sw = ctx.newTransformer("EPSG:4326", "EPSG:2065", allowOtherAxes = true)
    check sw.targetAxes[0].direction == "south"
    check sw.targetAxes[1].direction == "west"
    let s = sw.transform(Coord(x: 14.4, y: 50.1))
    check abs(s.x + p.y) < 1e-6 and abs(s.y + p.x) < 1e-6 # south = -north
    let gr = ctx.newTransformer("EPSG:4807", "EPSG:4326", allowOtherAxes = true)
    check gr.sourceAxes[0].unitName == "grad"
    # 0 grad from Paris (2.33722917 degrees east of Greenwich), 50 grad = 45
    # degrees; NTF to WGS 84 moves it by about 100 m (0.002 degree).
    let g = gr.transform(Coord(x: 0.0, y: 50.0))
    check abs(g.x - 2.33722917) < 0.005 and abs(g.y - 45.0) < 0.005

  test "geocentric X, Y, Z are accepted":
    let t = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    check t.targetAxes[0].direction == "geocentricX"
    check abs(t.transform(Coord(x: 0.0, y: 0.0, z: 0.0)).x - 6_378_137.0) < 1e-6

suite "axes: a negative scale factor":
  let ctx = newProjContext()
  let wgs84 = ctx.newCrs("EPSG:4326")
  # Hartebeesthoek94_Lo33: Transverse Mercator, scale factor -1, axes that say
  # east, north. Here without its code.
  let coded = ctx.newCrs("ESRI:102489").toWkt(multiline = false)
  let wkt = coded.replace(",ID[\"ESRI\",102489]]", "]")

  proc refusal(source, target: Crs): string =
    # The ProjAxisError's message, "" when the transformer is made.
    result = ""
    try:
      discard newTransformer(source, target)
    except ProjAxisError as e:
      result = e.msg

  proc refusedBothWays(definition: string): bool =
    let crs = ctx.newCrs(definition)
    result = negative in refusal(crs, wgs84) and negative in refusal(wgs84, crs)

  proc derived(base, a1, a2, b1, b2: string): string =
    # A CRS derived from the projected CRS base by an affine conversion.
    let conversion = base.replace("PROJCRS[", "BASEPROJCRS[")
    result =
      "DERIVEDPROJCRS[\"d\"," & conversion[0 ..< conversion.find(",CS[Cartesian")] &
      "],DERIVINGCONVERSION[\"a\"," &
      "METHOD[\"Affine parametric transformation\",ID[\"EPSG\",9624]]"
    for (name, value, unit, code) in [
      ("A0", "10", "LENGTHUNIT[\"metre\",1]", "8623"),
      ("A1", a1, "SCALEUNIT[\"coefficient\",1]", "8624"),
      ("A2", a2, "SCALEUNIT[\"coefficient\",1]", "8625"),
      ("B0", "20", "LENGTHUNIT[\"metre\",1]", "8639"),
      ("B1", b1, "SCALEUNIT[\"coefficient\",1]", "8640"),
      ("B2", b2, "SCALEUNIT[\"coefficient\",1]", "8641"),
    ]:
      result.add ",PARAMETER[\"" & name & "\"," & value & "," & unit & ",ID[\"EPSG\"," &
        code & "]]"
    result.add "],CS[Cartesian,2],AXIS[\"(E)\",east,ORDER[1],LENGTHUNIT[\"metre\",1]]," &
      "AXIS[\"(N)\",north,ORDER[2],LENGTHUNIT[\"metre\",1]]]"

  test "the 20 of the catalogue: refused as source and as target":
    for code in 102470 .. 102489:
      checkpoint "ESRI:" & $code
      check refusedBothWays("ESRI:" & $code)
    # The form that takes texts, and what the message says.
    for (source, target) in [("EPSG:4326", "ESRI:102489"), ("ESRI:102489", "EPSG:4326")]:
      try:
        discard ctx.newTransformer(source, target)
        checkpoint source & " -> " & target & " accepted"
        fail()
      except ProjAxisError as e:
        check e.msg.startsWith("Hartebeesthoek94_Lo33 (ESRI:102489): " & negative)
        check "allowOtherAxes = true" in e.msg
        check "getEpsgMatches" in e.msg
        check "EPSG:11296 to EPSG:11306" in e.msg

  test "without a code, in WKT1, compound, bound and derived":
    check ctx.newCrs(wkt).id == ""
    check refusedBothWays(wkt)
    for version in [wkt1Gdal, wkt1Esri]:
      check refusedBothWays(ctx.newCrs("ESRI:102489").toWkt(version))
    let height = ctx.newCrs("EPSG:3855").toWkt(multiline = false)
    let compound = "COMPOUNDCRS[\"c\"," & wkt & "," & height & "]"
    check refusedBothWays(compound)
    let bound =
      "BOUNDCRS[SOURCECRS[" & wkt & "],TARGETCRS[" & wgs84.toWkt(multiline = false) &
      "],ABRIDGEDTRANSFORMATION[\"t\"," &
      "METHOD[\"Geocentric translations (geog2D domain)\",ID[\"EPSG\",9603]]," &
      "PARAMETER[\"X-axis translation\",1,ID[\"EPSG\",8605]]," &
      "PARAMETER[\"Y-axis translation\",2,ID[\"EPSG\",8606]]," &
      "PARAMETER[\"Z-axis translation\",3,ID[\"EPSG\",8607]]]]"
    check refusedBothWays(bound)
    check refusedBothWays(derived(wkt, "1", "0", "0", "1"))

  test "a negative affine coefficient is no scale factor":
    # A turn by about 6 degrees, over a projection with a positive scale.
    let utm = ctx.newCrs("EPSG:32614").toWkt(multiline = false)
    let turned = ctx.newCrs(derived(utm, "0.995", "-0.1", "0.1", "0.995"))
    check refusal(turned, wgs84) == ""
    check refusal(wgs84, turned) == ""

  test "a PROJ string with a negative scale factor is no CRS for PROJ":
    # So it reaches no transformer, allowOtherAxes or not.
    for k in ["+k_0=-1", "+k=-1", "+k_0=-0.9996"]:
      for allow in [false, true]:
        expect ProjDefinitionError:
          discard ctx.newTransformer(
            "EPSG:4326",
            "+proj=tmerc +lon_0=33 " & k & " +ellps=WGS84 +type=crs",
            allowOtherAxes = allow,
          )

  proc withParameter(definition, name, value: string): string =
    # The WKT with the value of its parameter `name...` replaced, and no code.
    let start = definition.find("\",", definition.find("PARAMETER[\"" & name)) + 2
    result =
      definition[0 ..< start] & value & definition[definition.find(",", start) .. ^1]
    result = result[0 ..< result.rfind(",ID[")] & "]"

  template refusedAsUncomputed(definition: string, lon, lat: float) =
    # Refused with what was read and no advice, and no point can be computed.
    let crs = ctx.newCrs(definition)
    check refusal(crs, wgs84) == $crs & ": its scale factor is negative"
    check refusal(wgs84, crs) == $crs & ": its scale factor is negative"
    let t = newTransformer(wgs84, crs, allowOtherAxes = true)
    expect ProjTransformError:
      discard t.transform(Coord(x: lon, y: lat))

  test "what PROJ cannot compute: the message says only what was read":
    # Lambert, Mercator, stereographic; Transverse Mercator with a false easting.
    for (code, lon, lat) in [
      ("EPSG:27572", 2.0, 47.0),
      ("EPSG:3832", 150.0, 10.0),
      ("EPSG:28992", 5.0, 52.0),
      ("EPSG:32614", -99.5, 30.0),
    ]:
      checkpoint code
      let definition = ctx.newCrs(code).toWkt(multiline = false)
      refusedAsUncomputed(definition.withParameter("Scale factor", "-1"), lon, lat)
    refusedAsUncomputed(coded.withParameter("False northing", "1000"), 32.5, -27.0)

  test "a Transverse Mercator by its code alone or its name alone":
    const both = "METHOD[\"Transverse Mercator\",ID[\"EPSG\",9807]]"
    check both in wkt
    for one in [
      "METHOD[\"Gauss Kruger\",ID[\"EPSG\",9807]]", "METHOD[\"Transverse Mercator\"]",
      "METHOD[\"Transverse_Mercator\"]",
    ]:
      checkpoint one
      let definition = wkt.replace(both, one)
      check refusedBothWays(definition)
      let t = newTransformer(wgs84, ctx.newCrs(definition), allowOtherAxes = true)
      check abs(t.transform(Coord(x: 32.5, y: -27.0)).x - 49_627.818026) < 1e-6

  test "the CRS the message names":
    # getEpsgMatches: the same numbers, axes west, south, with the option.
    for code in 102470 .. 102489:
      checkpoint "ESRI:" & $code
      let esri = ctx.newCrs("ESRI:" & $code)
      let matches = esri.getEpsgMatches
      check matches.len == 1
      if matches.len == 1:
        let epsg = ctx.newCrs(matches[0].id)
        check refusal(wgs84, epsg) != ""
        let t = newTransformer(wgs84, epsg, allowOtherAxes = true)
        check t.targetAxes[0].direction == "west" and
          t.targetAxes[1].direction == "south"
        let u = newTransformer(wgs84, esri, allowOtherAxes = true)
        let p = t.transform(Coord(x: 25.0, y: -27.0))
        let q = u.transform(Coord(x: 25.0, y: -27.0))
        check abs(p.x - q.x) < 1e-6 and abs(p.y - q.y) < 1e-6
    # The Inverted ones: accepted as they are, the ESRI numbers negated.
    let inverted = ctx.findCrs("Hartebeesthoek94 / Inverted Lo")
    check inverted.len == 9
    for i, info in inverted:
      checkpoint info.id
      check info.name == "Hartebeesthoek94 / Inverted Lo" & $(17 + 2 * i)
      let t = ctx.newTransformer("EPSG:4326", info.id)
      check t.targetAxes[0].direction == "east" and t.targetAxes[1].direction == "north"
      let u =
        ctx.newTransformer("EPSG:4326", "ESRI:" & $(102481 + i), allowOtherAxes = true)
      let p = t.transform(Coord(x: 25.0, y: -27.0))
      let q = u.transform(Coord(x: 25.0, y: -27.0))
      check abs(p.x + q.x) < 1e-6 and abs(p.y + q.y) < 1e-6
    check inverted[0].id == "EPSG:11296" and inverted[^1].id == "EPSG:11306"

  test "asked for: the numbers of the EPSG CRS of the same system":
    for (esri, epsg, lon) in [
      ("ESRI:102470", "EPSG:22275", 15.5), ("ESRI:102489", "EPSG:2055", 32.5)
    ]:
      let t = ctx.newTransformer("EPSG:4326", esri, allowOtherAxes = true)
      check t.targetAxes[0].direction == "east" and t.targetAxes[1].direction == "north"
      let u = ctx.newTransformer("EPSG:4326", epsg, allowOtherAxes = true)
      check u.targetAxes[0].direction == "west" and u.targetAxes[1].direction == "south"
      let p = t.transform(Coord(x: lon, y: -27.0))
      let q = u.transform(Coord(x: lon, y: -27.0))
      check abs(p.x - q.x) < 1e-6 and abs(p.y - q.y) < 1e-6
      let back = ctx.newTransformer(esri, "EPSG:4326", allowOtherAxes = true)
      let r = back.transform(p)
      check abs(r.x - lon) < 1e-9 and abs(r.y + 27.0) < 1e-9
    # What 0.2.0 gave, west of the central meridian and south of the equator.
    let t = ctx.newTransformer("EPSG:4326", "ESRI:102489", allowOtherAxes = true)
    let p = t.transform(Coord(x: 32.5, y: -27.0))
    check abs(p.x - 49_627.818026) < 1e-6 and abs(p.y - 2_987_728.604413) < 1e-6

  test "nothing else in the catalogue is refused for it":
    # Krovak (EPSG:2065) as the target is refused for its own axes once the
    # source has passed, so only the check runs, not PROJ's search.
    let krovak = ctx.newCrs("EPSG:2065")
    var refused: seq[string] = @[]
    var passed = 0
    for info in ctx.crsCatalog({}, authority = "", deprecated = true, body = ""):
      let message = refusal(ctx.newCrs(info.id), krovak)
      if negative in message:
        refused.add info.id
      elif message.startsWith($krovak):
        inc passed
    var expected: seq[string] = @[]
    for code in 102470 .. 102489:
      expected.add "ESRI:" & $code
    check refused == expected
    check passed > 10_000
