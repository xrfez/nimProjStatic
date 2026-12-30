## `getEpsgMatches`: what PROJ suggests for a CRS, with which confidence.
##
## Seen to fail with each of these, one at a time: matches kept only at 100,
## no unwrapping of a bound CRS, a candidate without a code listed, the
## confidence list or the match list not freed (or not when a call raises), a
## match or a bound match's base not destroyed, the
## errors for a failed search and an unreadable match removed, no thread check;
## no second search for a CRS PROJ refuses, every bound CRS searched by its base,
## a bound CRS with an empty list searched by its base too, a compound CRS's
## bound parts kept, the base or a compound's parts not destroyed, a refused
## base's error dropped; `isEquivalentTo` made to ignore the order of projected
## axes.
## The ties test failed with the EPSG v13.102 list, which lacked EPSG:23914.

import std/[algorithm, sequtils, strutils, typedthreads, unittest]
import nimProjStatic

when defined(nimProjStaticRunner):
  import nimProjStatic/private/abiidentify

when defined(linux):
  type MallInfo {.importc: "struct mallinfo2", header: "<malloc.h>".} = object
    uordblks, hblkhd: csize_t

  proc mallinfo2(): MallInfo {.importc, header: "<malloc.h>".}

  proc allocated(): int =
    # Bytes C's malloc has handed out and not had back.
    let m = mallinfo2()
    int(m.uordblks + m.hblkhd)

let ctx = newProjContext()

proc crs(text: string): Crs =
  ctx.newCrs(text)

proc esri(code: string): Crs =
  let wkt = crs(code).toWkt(wkt1Esri)
  doAssert "AUTHORITY[" notin wkt
  result = crs(wkt)
  doAssert result.id == ""

proc matches(c: Crs): seq[(string, int)] =
  c.getEpsgMatches.mapIt((it.id, it.confidence))

const
  utm14 = "+proj=utm +zone=14 +datum=WGS84 +type=crs"
  utm14Grid = "+proj=utm +zone=14 +ellps=clrk66 +nadgrids=@conus +type=crs"
  noDatum = "+proj=utm +zone=14 +ellps=GRS80 +type=crs"
  madeUp = "+proj=tmerc +lon_0=-97.1234 +k=0.9996 +x_0=500000 +datum=WGS84 +type=crs"

proc ed50(shift: string): string =
  # ED50 / UTM zone 32N in WKT1 with a TOWGS84 of its own.
  crs("EPSG:23032").toWkt(wkt1Gdal, multiline = false).replace(
    """,AUTHORITY["EPSG","7022"]]""", "],TOWGS84[" & shift & ",0,0,0,0]"
  )

proc gridBound(code: string): string =
  # The CRS of `code` in WKT2, bound to WGS 84 by a grid.
  """BOUNDCRS[SOURCECRS[""" & crs(code).toWkt(multiline = false) & """],TARGETCRS[""" &
    crs("EPSG:4326").toWkt(multiline = false) &
    """],ABRIDGEDTRANSFORMATION["shift",METHOD["NTv2",ID["EPSG",9615]],
    PARAMETERFILE["Latitude and longitude difference file","@none.gsb"]]]"""

proc geoidBound(code: string): string =
  # The height CRS of `code` in WKT2, bound to WGS 84 (3D) by a geoid model.
  """BOUNDCRS[SOURCECRS[""" & crs(code).toWkt(multiline = false) & """],TARGETCRS[""" &
    crs("EPSG:4979").toWkt(multiline = false) &
    """],ABRIDGEDTRANSFORMATION["geoid",METHOD["Geoid (height correction) model",ID["EPSG",9666]],
    PARAMETERFILE["Geoid (height correction) model file","@g2012a.gtx"]]]"""

proc directions(c: Crs): seq[(string, float)] =
  c.axes.mapIt((it.direction, it.unitFactor))

proc useForeign(a: ptr tuple[c: Crs, refused: bool]) {.thread.} =
  try:
    discard a.c.getEpsgMatches
  except ProjThreadError:
    a.refused = true

suite "identify":
  test "ESRI WKT without an identifier":
    let a = esri("EPSG:2277")
    check a.matches[0] == ("EPSG:2277", 100)
    check a.getEpsgMatches[0].name == "NAD83 / Texas Central (ftUS)"
    check a.id == ""
    check esri("EPSG:32614").matches[0] == ("EPSG:32614", 100)
    # Longitude first in ESRI's text: the same only with the axis order aside.
    let g = esri("EPSG:4326")
    check g.matches == @[("EPSG:4326", 100)]
    check not g.isEquivalentTo(crs("EPSG:4326"))
    check g.isEquivalentTo(crs("EPSG:4326"), ignoreAxisOrder = true)

  test "projected axes in another order: not equivalent, the same x and y":
    for code in ["EPSG:3035", "EPSG:31467", "EPSG:2180", "EPSG:2193"]:
      let a = esri(code)
      let b = crs(code)
      check a.matches[0] == (code, 100)
      check not a.isEquivalentTo(b, ignoreAxisOrder = true)
      check a.directions[0][0] == "east" and b.directions[0][0] == "north"
      check a.directions == b.directions.reversed
      let lonLat =
        if code == "EPSG:2193":
          Coord(x: 174.0, y: -41.0)
        else:
          Coord(x: 10.0, y: 52.0)
      let wgs84 = crs("EPSG:4326")
      let p = newTransformer(wgs84, a).transform(lonLat)
      let q = newTransformer(wgs84, b).transform(lonLat)
      check abs(p.x - q.x) < 1e-6 and abs(p.y - q.y) < 1e-6

  test "a PROJ string, PROJ JSON and a vertical CRS":
    let a = crs(utm14)
    let before = a.toWkt
    check a.matches == @[("EPSG:32614", 70)]
    check a.id == "" and a.toWkt == before
    let json = """{"type": "GeographicCRS", "name": "WGS 84",
      "datum": {"type": "GeodeticReferenceFrame", "name": "World Geodetic System 1984",
        "ellipsoid": {"name": "WGS 84", "semi_major_axis": 6378137,
          "inverse_flattening": 298.257223563}},
      "coordinate_system": {"subtype": "ellipsoidal", "axis": [
        {"name": "Latitude", "abbreviation": "lat", "direction": "north", "unit": "degree"},
        {"name": "Longitude", "abbreviation": "lon", "direction": "east", "unit": "degree"}]}}"""
    check crs(json).id == ""
    check crs(json).matches == @[("EPSG:4326", 100)]
    check esri("EPSG:5703").matches == @[("EPSG:5703", 100)]

  test "a CRS with a code gives itself, a deprecated one too":
    for code in ["EPSG:2277", "EPSG:4326", "EPSG:2036"]:
      check crs(code).matches == @[(code, 100)]
    check crs(crs("EPSG:2277").toWkt).matches == @[("EPSG:2277", 100)]

  test "ties are all there, in PROJ's order":
    # EPSG v13.108 added NATRF2022e2020 / UTM zone 14N (EPSG:23914).
    var expected: seq[(string, int)]
    for code in [
      6369, 4487, 26914, 6343, 3158, 22214, 22314, 22414, 22614, 22714, 22814, 3744,
      3721, 23914, 31968,
    ]:
      expected.add ("EPSG:" & $code, 70)
    check crs(noDatum).matches == expected

  test "a unit other than the EPSG CRS's":
    let a = crs("+proj=utm +zone=14 +datum=NAD83 +units=us-ft +type=crs")
    check a.matches == @[("EPSG:26914", 50)]
    check not a.isEquivalentTo(crs("EPSG:26914"), ignoreAxisOrder = true)

  test "a bound CRS gives its base's code":
    let a = crs("+proj=utm +zone=32 +ellps=intl +towgs84=-87,-98,-121 +type=crs")
    check a.matches == @[("EPSG:23032", 70)]
    check a.getEpsgMatches[0].name == "ED50 / UTM zone 32N"
    # EPSG knows the first shift, not the second; the code carries neither.
    let known = crs(ed50("-87,-98,-121"))
    check known.matches == @[("EPSG:23032", 100)]
    check not known.isEquivalentTo(crs("EPSG:23032"), ignoreAxisOrder = true)
    check crs(ed50("500,500,500")).matches == @[("EPSG:23032", 70)]

  test "a grid shift PROJ cannot search with: the CRS without it":
    let a = crs(utm14Grid)
    check a.matches == @[("EPSG:26714", 70)]
    check a.id == "" and "nadgrids" in a.toWkt
    check not a.isEquivalentTo(crs("EPSG:26714"), ignoreAxisOrder = true)
    check crs(a.toWkt).matches == @[("EPSG:26714", 70)]
    for datum in ["+datum=WGS84", "+ellps=WGS84"]:
      check crs("+proj=utm +zone=14 " & datum & " +nadgrids=@null +type=crs").matches ==
        @[("EPSG:32614", 70)]
    check crs(gridBound("EPSG:27700")).matches == @[("EPSG:27700", 100)]
    check crs(gridBound("EPSG:7405")).matches == @[("EPSG:7405", 100)]

  test "a geoid shift: an empty list, not the base's code":
    # EPSG:5703 without its geoid model would give its own code at 100.
    check crs(geoidBound("EPSG:5703")).getEpsgMatches.len == 0

  test "a compound CRS with a grid shift in a part":
    check crs(
      "+proj=longlat +datum=WGS84 +nadgrids=@null +geoidgrids=@egm96.gtx +type=crs"
    ).matches ==
      crs("+proj=longlat +datum=WGS84 +geoidgrids=@egm96.gtx +type=crs").matches
    let britain = crs(
      "+proj=tmerc +lat_0=49 +lon_0=-2 +k=0.9996012717 +x_0=400000 +y_0=-100000 " &
        "+ellps=airy +nadgrids=@OSTN15 +type=crs"
    ).toWkt
    check crs("COMPOUNDCRS[\"site\"," & britain & "," & crs("EPSG:5701").toWkt & "]").matches ==
      @[("EPSG:7405", 25)]

  test "compound CRS":
    check crs("EPSG:2277+6360").matches == @[("EPSG:8781", 100)]
    check crs("EPSG:2277+5703").matches == @[("EPSG:8781", 25)]
    # EPSG has no compound CRS for this pair.
    check crs("EPSG:32614+5703").matches.len == 0

  test "nothing matches: empty, not an error":
    check crs(madeUp).getEpsgMatches.len == 0
    check crs(
      """ENGCRS["site", EDATUM["peg"], CS[Cartesian,2], AXIS["x",east],
      AXIS["y",north], LENGTHUNIT["metre",1]]"""
    ).getEpsgMatches.len == 0

  when defined(nimProjStaticRunner):
    test "a failure of PROJ is an error":
      let a = crs(utm14)
      failIdentify = true
      expect ProjError:
        discard a.getEpsgMatches
      # The search with the base fails too.
      expect ProjError:
        discard crs(utm14Grid).getEpsgMatches
      failIdentify = false
      failIdentifyRead = true
      expect ProjError:
        discard a.getEpsgMatches
      failIdentifyRead = false
      check a.matches.len == 1

  when defined(linux):
    test "1000 calls do not grow the program":
      # An int list left behind is 32 bytes a call, a match far more.
      proc growth(c: Crs, raises: bool, calls = 1000): int =
        proc call() =
          try:
            discard c.getEpsgMatches
          except ProjError:
            doAssert raises

        for i in 1 .. 100:
          call() # PROJ's caches fill
        let before = allocated()
        for i in 1 .. calls:
          call()
        allocated() - before

      let a = crs("EPSG:32614")
      check growth(a, false) < 16_000
      # A bound match also has its base to free (a slower search: fewer calls).
      check growth(
        crs("+proj=utm +zone=14 +ellps=WGS84 +towgs84=0,0,0 +type=crs"), false, 100
      ) < 16_000
      # A CRS PROJ refuses: the base, or the compound's parts, to free.
      let grid = crs(utm14Grid)
      let compound = crs(
        "+proj=longlat +datum=WGS84 +nadgrids=@null +geoidgrids=@egm96.gtx +type=crs"
      )
      check growth(grid, false, 100) < 16_000
      check growth(compound, false, 100) < 16_000
      when defined(nimProjStaticRunner):
        failIdentifyRead = true
        check growth(a, true) < 16_000
        check growth(grid, true, 100) < 16_000
        failIdentifyRead = false
        failIdentify = true
        check growth(grid, true) < 16_000
        check growth(compound, true) < 16_000
        failIdentify = false
  elif defined(macosx):
    echo "skipped: the allocation check uses glibc's mallinfo2"

  test "another thread is refused":
    var arg = (c: crs(utm14), refused: false)
    var t: Thread[ptr tuple[c: Crs, refused: bool]]
    createThread(t, useForeign, addr arg)
    joinThread(t)
    check arg.refused
