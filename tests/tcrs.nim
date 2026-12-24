import std/[strutils, unittest]
import nimProjStatic

suite "crs":
  let ctx = newProjContext()

  test "from an EPSG code":
    let c = ctx.newCrs("EPSG:32614")
    check c.name == "WGS 84 / UTM zone 14N"
    check c.id == "EPSG:32614"
    check $c == "WGS 84 / UTM zone 14N (EPSG:32614)"
    check not c.isNil

  test "from a PROJ string":
    let c = ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +units=m +type=crs")
    check c.id == ""
    check c.isEquivalentTo(ctx.newCrs("EPSG:32614"))

  test "from WKT, and back":
    let c = ctx.newCrs("EPSG:2277")
    for v in WktVersion:
      let w = c.toWkt(v)
      check w.len > 0
      check ctx.newCrs(w).isEquivalentTo(c)
    check c.toWkt(multiline = false).count('\n') == 0
    check c.toWkt.count('\n') > 10
    check ctx.newCrs("EPSG:2277") == c

  test "equality and equivalence":
    let a = ctx.newCrs("EPSG:4326")
    let b = ctx.newCrs("EPSG:4326")
    check a == b
    check a == a
    let lonLat = ctx.newCrs("+proj=longlat +datum=WGS84 +type=crs")
    check a != lonLat
    check not a.isEquivalentTo(lonLat)
    check a.isEquivalentTo(lonLat, ignoreAxisOrder = true)
    check a != ctx.newCrs("EPSG:4269")
    check not a.isEquivalentTo(ctx.newCrs("EPSG:4269"), ignoreAxisOrder = true)

  test "an empty Crs":
    var e: Crs
    check e.isNil
    check $e == "(empty Crs)"
    check e == Crs()
    check e != ctx.newCrs("EPSG:4326")
    expect ValueError:
      discard newTransformer(e, ctx.newCrs("EPSG:4326"))

  test "definitions PROJ cannot read":
    for d in [
      "EPSG:99999999", "foo", "", "GEOGCRS[\"broken\"", "+proj=nosuch +type=crs"
    ]:
      try:
        discard ctx.newCrs(d)
        checkpoint "accepted: " & d
        fail()
      except ProjDefinitionError as e:
        check e.msg.startsWith("cannot read CRS '" & d & "': ")
        check e.code != 0
        check "PROJ gave no reason" notin e.msg

  test "definitions that are not a CRS":
    for d in [
      "+proj=utm +zone=14", "urn:ogc:def:ellipsoid:EPSG::7030",
      "urn:ogc:def:coordinateOperation:EPSG::16014",
      "ELLIPSOID[\"WGS 84\",6378137,298.257223563]",
    ]:
      try:
        discard ctx.newCrs(d)
        checkpoint "accepted: " & d
        fail()
      except ProjDefinitionError as e:
        check "not a CRS" in e.msg
    try:
      discard ctx.newCrs("+proj=utm +zone=14")
    except ProjDefinitionError as e:
      check "+type=crs" in e.msg

  test "a CRS WKT1 cannot hold":
    let c = ctx.newCrs("EPSG:4979") # WGS 84, 3D: WKT2 only
    check c.toWkt(wkt2015).len > 0
    try:
      discard c.toWkt(wkt1Gdal)
      fail()
    except ProjError as e:
      check "WKT1" in e.msg
