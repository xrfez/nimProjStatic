import std/[options, strutils, unittest]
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

  # Seen not to compile without the overload of `newTransformer` for a context
  # and two Crs; to fail with its context check removed, and with each of the
  # five options in turn not passed on.
  test "a transformer from two Crs, called on their context":
    let a = ctx.newCrs("EPSG:4267")
    let b = ctx.newCrs("EPSG:4269")
    let europe = Coord(x: 10.0, y: 50.0)
    let texas = some(LonLatBox(west: -100.0, south: 29.0, east: -98.0, north: 31.0))
    let plain = ctx.newTransformer(a, b)
    discard plain.transform(europe)
    check ctx.newTransformer(a, b, area = texas).candidates.len < plain.candidates.len
    expect ProjTransformError:
      discard ctx.newTransformer(a, b, allowBallpark = false).transform(europe)
    expect ProjTransformError:
      discard
        ctx.newTransformer(a, b, onlyBest = true).transform(Coord(x: -99.0, y: 30.0))
    expect ProjTransformError:
      discard ctx.newTransformer(a, b, refuseOutsideArea = true).transform(europe)
    let south = ctx.newCrs("EPSG:2065") # axes south, west
    expect ProjAxisError:
      discard ctx.newTransformer(a, south)
    check ctx.newTransformer(a, south, allowOtherAxes = true).targetAxes.len == 2

  # Seen to fail with the old message "the two CRS come from different contexts".
  test "a Crs of another context than the one called on is refused":
    let other = newProjContext()
    let mine = ctx.newCrs("EPSG:4326")
    let theirs = other.newCrs("EPSG:32614")
    for (source, target) in [(mine, theirs), (theirs, mine), (theirs, theirs)]:
      try:
        discard ctx.newTransformer(source, target)
        fail()
      except ValueError as e:
        check e.msg ==
          "newTransformer: a CRS comes from another context than the one it is called on"
    try:
      discard newTransformer(mine, theirs)
      fail()
    except ValueError as e:
      check e.msg == "newTransformer: the two CRS come from different contexts"
    expect ValueError:
      discard ctx.newTransformer(Crs(), mine)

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

  # Seen to fail with stripping, the hint or PROJ's reason removed in turn.
  # Digits that are no code ("99999999") still get the spelling: the failure
  # is the form, and EPSG:99999999 then fails as a missing code.
  test "rejected bare digits give PROJ's reason and the authority spelling":
    for (definition, code, reason) in [
      ("4326", "4326", "unrecognized format / unknown name"),
      (" 4326 ", "4326", "several objects matching this name"),
      ("99999999", "99999999", "unrecognized format / unknown name"),
    ]:
      checkpoint definition
      try:
        discard ctx.newCrs(definition)
        fail()
      except ProjDefinitionError as e:
        check e.code != 0
        check e.msg.startsWith(
          "cannot read CRS '" & definition & "': proj_create: " & reason
        )
        check e.msg.endsWith("; write \"EPSG:" & code & "\"")

  # Seen to fail with the nonempty check and the digits check removed, each alone.
  test "unrelated failures give only PROJ's reason":
    for definition in [
      "+init=epsg:27700", "+init=EPSG:27700 +type=crs", "init=epsg:4326",
      "+type=crs +init=epsg:4326", "+no_defs +init=epsg:27700",
      "type=crs init=epsg:4326 no_defs", "+init=epsg:27700 +type=crs +no_defs",
      "+NO_DEFS +Type=CRS +init=EpsG:27700", "+init=esri:102100", "+other=epsg:27700",
      "+init=epsg:27700x", "+init=epsg:", "43 26", "foo", "",
      "+init=epsg:2277 +units=m", "+init=epsg:27700 +towgs84=0,0,0",
      "+init=epsg:4326 +proj=utm +zone=14", "+units=m +init=epsg:2277",
      "+init=epsg:27700 +type=crs +units=m", "+init=epsg:4326 +init=epsg:27700",
      "+init=epsg:4326 +over",
    ]:
      checkpoint definition
      try:
        discard ctx.newCrs(definition)
        fail()
      except ProjDefinitionError as e:
        check "write \"EPSG:" notin e.msg
        check e.msg.startsWith("cannot read CRS '" & definition & "': ")
        check e.code != 0

  # Seen to fail with the digit hint removed.
  test "transformer text arguments use the same hint rule":
    try:
      discard ctx.newTransformer("4326", "EPSG:27700")
      fail()
    except ProjDefinitionError as e:
      check e.msg.endsWith("write \"EPSG:4326\"")
    try:
      discard newTransformer(ctx, "EPSG:4326", "+init=epsg:27700")
      fail()
    except ProjDefinitionError as e:
      check "write \"EPSG:" notin e.msg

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
      check "write \"EPSG:" notin e.msg

  test "a CRS WKT1 cannot hold":
    let c = ctx.newCrs("EPSG:4979") # WGS 84, 3D: WKT2 only
    check c.toWkt(wkt2015).len > 0
    try:
      discard c.toWkt(wkt1Gdal)
      fail()
    except ProjError as e:
      check "WKT1" in e.msg
