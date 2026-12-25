# The reason this package exists: a better operation that PROJ cannot run for
# want of a grid is reported, never silently replaced, and only where it
# would be better.
#
# No place: seen to fail with each part of `place`'s condition removed (the
# finite longitude, the latitude within 90, its tolerance), with betterAt's
# raise removed, and with betterIn's (an empty list came back), also the one for
# a geocentric source, and with that one raised for empty arrays too.
#
# A folder named with a trailing separator: seen to fail with the name kept
# whole where PROJ gets it, where a path is judged and where a report looks for
# a file, with one separator dropped only, and with each part of a path that
# leaves the folder or is empty let through.

import std/[math, options, os, strutils, unittest]
import nimProjStatic
import nimProjStatic/private/core # the folder's name as PROJ gets it
import fixtures

const
  nad27 = "EPSG:32039" # NAD27 / Texas Central, US survey feet
  nad83 = "EPSG:2277" # NAD83 / Texas Central (ftUS)
  conus = "us_noaa_conus.tif"

let
  point = Coord(x: 2_100_000.0, y: 500_000.0)
  texas = LonLatBox(west: -100.0, south: 29.0, east: -97.0, north: 32.0)

proc distanceMetres(a, b: Coord): float =
  metres(hypot(a.x - b.x, a.y - b.y))

proc names(grids: seq[GridUse]): seq[string] =
  for g in grids:
    result.add g.name

suite "grids":
  test "a missing grid is detected and named":
    let ctx = newProjContext()
    let t = ctx.newTransformer(nad27, nad83)
    check not t.isBestAnywhere
    check t.betterAnywhere.len > 0
    for op in t.betterAnywhere:
      check not op.available
      check not op.ballpark
      check op.accuracy.isSome and op.accuracy.get < 1.0
    for g in t.missingGridsAnywhere:
      check not g.available
      check g.path == ""
    check conus in t.missingGridsAnywhere.names
    for g in t.missingGridsAnywhere:
      if g.name == conus:
        check g.url == "https://cdn.proj.org/" & conus
    # What PROJ falls back to is in the candidates, and is worse.
    discard t.transform(point)
    let used = t.lastUsedOperation.get
    check used.available
    check used.grids.len == 0
    check used.accuracy.isSome and used.accuracy.get >= 1.0
    check t.candidates[t.lastOutcome.operation].name == used.name
    check t.lastOutcome.worstAccuracy == used.accuracy

  test "with the grid, it is used and nothing is reported":
    let ctx = newProjContext([gridDir])
    let t = ctx.newTransformer(nad27, nad83)
    check t.isBestAnywhere
    check t.missingGridsAnywhere.len == 0
    discard t.transform(point)
    let used = t.lastUsedOperation.get
    check "NAD27 to NAD83 (1)" in used.name
    check used.accuracy == some(0.15)
    check used.grids.len == 1
    check used.grids[0].name == conus
    check used.grids[0].available
    check used.grids[0].path.endsWith(conus)
    check t.lastOutcome.isClean

  test "the two differ by the fallback's error (2.18 m here)":
    let without = newProjContext().newTransformer(nad27, nad83).transform(point)
    let with = newProjContext([gridDir]).newTransformer(nad27, nad83).transform(point)
    let d = distanceMetres(without, with)
    check d > 2.0 and d < 2.4

  test "a grid directory added later serves new transformers":
    var ctx = newProjContext()
    let before = ctx.newTransformer(nad27, nad83)
    check not before.isBestAnywhere
    ctx.addGridDirectory(gridDir)
    let after = ctx.newTransformer(nad27, nad83)
    check after.isBestAnywhere
    let a = before.transform(point)
    let b = after.transform(point)
    check distanceMetres(a, b) > 2.0
    check "NAD27 to NAD83 (1)" in after.lastUsedOperation.get.name

  test "a grid directory named with trailing separators":
    proc nameShift(ctx: ProjContext, grid: string): GridUse =
      # The record of a grid named in a PROJ string; used when it is there.
      let t = ctx.newTransformer(
        "+proj=longlat +ellps=clrk66 +nadgrids=" & grid & " +type=crs", "EPSG:4326"
      )
      result = t.candidates[0].grids[0]
      if result.available:
        check t.transform(Coord(x: -98.0, y: 30.0)).x != -98.0

    proc servedBy(ctx: ProjContext, dir: string) =
      check ctx.gridDirectories == @[absolutePath(dir)]
      let t = ctx.newTransformer(nad27, nad83)
      check t.isBestAnywhere
      discard t.transform(point)
      check t.lastUsedOperation.get.grids[0].path == gridDir / conus
      # Looked for by this package, not by PROJ.
      check ctx.nameShift("@" & conus).path == gridDir / conus
      check ctx.nameShift(gridDir / conus).available
      for refused in [
        gridDir & "//" & conus,
        gridDir & "/./" & conus,
        gridDir & "/../grids/" & conus,
        "/" & conus,
      ]:
        checkpoint refused
        check not ctx.nameShift(refused).available

    proc serves(dir: string) =
      checkpoint dir
      var later = newProjContext()
      later.addGridDirectory(dir)
      # Two calls: a loop over both contexts copies them with Nim 2.2.0.
      servedBy(newProjContext([dir]), dir)
      servedBy(later, dir)

    let here = getCurrentDir()
    for ending in ["", "/", "//", "///"]:
      serves(gridDir & ending)
      setCurrentDir(testsDir / "data")
      try:
        serves("grids" & ending)
        serves("./grids" & ending)
        setCurrentDir(gridDir)
        serves("." & ending)
      finally:
        setCurrentDir(here)

  test "the root of a disk as a grid directory":
    # A name with folders in it is looked for below the root.
    let path = gridDir / conus
    let colon = path.find(':') # after the drive's letter; -1 where there is none
    let (drive, below) = (path.substr(0, colon), path.substr(colon + 2))
    for root in [drive & "/", drive & "//"]:
      checkpoint root
      let ctx = newProjContext([root])
      check ctx.gridDirectories == @[root]
      for name in [below, "@" & below, path]:
        checkpoint name
        let t = ctx.newTransformer(
          "+proj=longlat +ellps=clrk66 +nadgrids=" & name & " +type=crs", "EPSG:4326"
        )
        check t.candidates[0].grids[0].available
        check t.transform(Coord(x: -98.0, y: 30.0)).x != -98.0
    const either = {'/', '\\'} # the separators of Windows
    check searchDir("C:\\", either) == "C:"
    check searchDir("C:\\/\\", either) == "C:"
    check searchDir("\\\\server\\share\\", either) == "\\\\server\\share"
    check searchDir("C:\\grids", either) == "C:\\grids"
    check searchDir("/a\\", {'/'}) == "/a\\"

  test "onlyBest refuses the fallback; equal accuracy is not better":
    let t = newProjContext().newTransformer(nad27, nad83, onlyBest = true)
    try:
      discard t.transform(point)
      fail()
    except ProjTransformError as e:
      check conus in e.msg or "nadcon5" in e.msg
    var xs = [point.x]
    var ys = [point.y]
    check t.transform(xs, ys).failed == 1
    # PROJ ranks NADCON5 (7) above NADCON (1), both stated at 0.15 m: with
    # only the NADCON grid, "only best" still refuses, naming the other grid.
    # The report judges by stated accuracy: the equal one is not better.
    let withGrid =
      newProjContext([gridDir]).newTransformer(nad27, nad83, onlyBest = true)
    check withGrid.isBestAnywhere
    var nadcon5 = false
    for c in withGrid.candidates:
      if "NAD27 to NAD83 (7)" in c.name:
        nadcon5 = true
        check not c.available and c.accuracy == some(0.15)
    check nadcon5
    try:
      discard withGrid.transform(point)
      fail()
    except ProjTransformError as e:
      check "us_noaa_nadcon5_nad27_nad83_1986_conus.tif" in e.msg

  test "better is judged where the work is":
    # NAD27 -> NAD83 over North America: with the CONUS grid, Alaska's and
    # Canada's are still missing, which says nothing about work in Texas.
    let ctx = newProjContext([gridDir])
    let all = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    check not all.isBestAnywhere
    check "us_noaa_alaska.tif" in all.missingGridsAnywhere.names
    check all.betterIn(texas).len == 0
    check all.betterAt(Coord(x: -99.0, y: 30.0)).len == 0
    let inAlaska = all.betterAt(Coord(x: -150.0, y: 61.0)).missingGrids.names
    check "us_noaa_alaska.tif" in inAlaska and conus notin inAlaska
    let xs = [-99.0, -98.0, -97.5]
    let ys = [30.0, 31.0, 29.5]
    check all.betterIn(xs, ys).len == 0
    # Without the CONUS grid, Texas has better operations, all needing it.
    let none = newProjContext().newTransformer("EPSG:4267", "EPSG:4269")
    check none.betterIn(xs, ys).len > 0
    check conus in none.betterIn(texas).missingGrids.names
    # An area of interest is where betterAnywhere judges.
    let inTexas = ctx.newTransformer("EPSG:4267", "EPSG:4269", area = some(texas))
    check inTexas.isBestAnywhere
    check inTexas.candidates.len < all.candidates.len
    check inTexas.area == some(texas)

  test "better means strictly better than what is used there":
    # Without the grid, PROJ uses an 11 m operation in Texas: everything
    # listed there is stated better than that, and needs a missing grid.
    let t = newProjContext().newTransformer("EPSG:4267", "EPSG:4269")
    let p = Coord(x: -99.0, y: 30.0)
    discard t.transform(p)
    let used = t.lastUsedOperation.get.accuracy.get
    check used == 11.0
    let better = t.betterAt(p)
    check better.len > 0
    for op in better:
      check op.accuracy.get < used
      check [op].missingGrids.len > 0
    # Everywhere, far fewer than all the operations needing a missing grid.
    var skipped = 0
    for c in t.candidates:
      if not c.available:
        inc skipped
    check t.betterAnywhere.len < skipped

  test "unknown accuracy":
    # Only a ballpark operation (accuracy unknown) can run without the geoid
    # grid: every operation with that grid is better.
    let t = newProjContext().newTransformer("EPSG:4979", "EPSG:9518")
    check t.betterAnywhere.len > 0
    discard t.transform(Coord(x: 10.0, y: 50.0, z: 100.0))
    check t.lastOutcome.ballpark == 1 and t.lastOutcome.unknownAccuracy == 1
    check t.lastOutcome.worstAccuracy.isNone
    check t.betterAt(Coord(x: 10.0, y: 50.0)).len > 0
    # ED50 -> WGS 84 in Kuwait: the operation that runs states no accuracy,
    # and none needing a grid is there to be better.
    let ed50 = newProjContext().newTransformer("EPSG:4230", "EPSG:4326")
    let kuwait = Coord(x: 47.9, y: 29.3)
    discard ed50.transform(kuwait)
    check not ed50.lastUsedOperation.get.ballpark
    check ed50.lastUsedOperation.get.accuracy.isNone
    check ed50.lastOutcome.unknownAccuracy == 1
    check ed50.betterAt(kuwait).len == 0
    check ed50.betterAt(Coord(x: -3.7, y: 40.4)).len > 0 # Madrid: a 1 m grid

  test "a transform that needs no grid reports nothing":
    let t = newProjContext().newTransformer("EPSG:4326", "EPSG:32614")
    check t.isBestAnywhere
    check t.candidates.len >= 1
    check t.candidates[0].grids.len == 0

suite "better: what is no place is refused, never \"nothing better\"":
  let ctx = newProjContext()
  const sourceCrs = "give points in the source CRS, as they are before the transform"

  proc refusal(t: Transformer, p: Coord): string =
    # betterAt's ProjTransformError, "" when it answers.
    result = ""
    try:
      discard t.betterAt(p)
    except ProjTransformError as e:
      result = e.msg

  proc refusal(t: Transformer, x, y: openArray[float]): string =
    result = ""
    try:
      discard t.betterIn(x, y)
    except ProjTransformError as e:
      result = e.msg

  test "the result passed for the point":
    # A geographic and a compound source, on their own data: two operations
    # and more are better in Texas.
    for (source, target) in [
      ("EPSG:4267", "EPSG:26914"), ("EPSG:4267+EPSG:5703", "EPSG:4269+EPSG:5703")
    ]:
      checkpoint source
      let t = ctx.newTransformer(source, target)
      check t.betterAt(Coord(x: -99.0, y: 30.0)).len >= 2
      let utm = ctx.newTransformer("EPSG:4267", "EPSG:26914")
      let p = utm.transform(Coord(x: -99.0, y: 30.0))
      check t.refusal(p) ==
        "no longitude and latitude for (" & $p.x & ", " & $p.y & "): " & sourceCrs
      check t.refusal([p.x], [p.y]) == t.refusal(p)
      # The same arrays, before and after the transform in place.
      var xs = [-99.0, -98.0, -97.5]
      var ys = [30.0, 31.0, 29.5]
      check t.betterIn(xs, ys).len >= 2
      check utm.transform(xs, ys).failed == 0
      check t.refusal(xs, ys) ==
        "no longitude and latitude for (" & $xs[0] & ", " & $ys[0] &
        ") and 2 more, all the points given: " & sourceCrs

  test "NaN, infinity and a latitude beyond a pole, in degrees":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:26914")
    for (x, y) in [
      (NaN, 30.0),
      (Inf, 30.0),
      (-Inf, 30.0),
      (-99.0, NaN),
      (-99.0, Inf),
      (-99.0, 90.001),
      (-99.0, -90.001),
    ]:
      checkpoint $x & ", " & $y
      check "no longitude and latitude for (" in t.refusal(Coord(x: x, y: y))
      check "no longitude and latitude for (" in t.refusal([x], [y])
      # Among others it is left out.
      check t.betterIn([x, -99.0], [y, 30.0]).len == 2
      check t.betterIn([-99.0, x], [30.0, y]).len == 2
    # The poles are places, and so is a longitude past the antimeridian.
    for y in [90.0, -90.0]:
      check t.refusal(Coord(x: -99.0, y: y)) == ""
      check t.refusal([-99.0], [y]) == ""
    check t.betterAt(Coord(x: 261.0, y: 30.0)).len == 2

  test "a pole in grads is a place":
    let t = ctx.newTransformer("EPSG:4807", "EPSG:4326", allowOtherAxes = true)
    for y in [100.0, -100.0]:
      check t.refusal(Coord(x: 0.0, y: y)) == ""

  test "a projected source":
    let t = ctx.newTransformer(nad27, nad83)
    check t.betterAt(point).len == 2
    check t.betterIn([point.x], [point.y]).len == 2
    check "no longitude and latitude for (nan, 1.0)" in t.refusal(Coord(x: NaN, y: 1.0))
    # What a transform leaves for points that failed.
    check "no longitude and latitude for (inf, inf) and 1 more" in
      t.refusal([Inf, Inf], [Inf, Inf])
    check t.betterIn([Inf, point.x], [Inf, point.y]).len == 2

  test "a geocentric source":
    let t = ctx.newTransformer("EPSG:4978", "EPSG:4267")
    let p = ctx.newTransformer("EPSG:4979", "EPSG:4978").transform(
        Coord(x: -99.0, y: 30.0, z: 0.0)
      )
    check t.betterAt(p).len == 2
    check "no longitude and latitude for (inf, 0.0)" in t.refusal(Coord(x: Inf, y: 0.0))
    # X and Y without Z are no place: judged with Z = 0, on the equator, the
    # list was empty.
    let refused = t.refusal([p.x], [p.y])
    check "X and Y without Z are no place" in refused
    for way in ["betterAt", "a box", "betterForLast"]:
      check way in refused
    check t.refusal([Inf, p.x], [0.0, p.y]) == refused
    check t.betterIn(newSeq[float](), newSeq[float]()).len == 0
    expect ValueError:
      discard t.betterIn([p.x], newSeq[float]())
    # The ways it names.
    let there = LonLatBox(west: -99, south: 30, east: -99, north: 30)
    check t.betterIn(there).len == 2
    discard t.transform(p)
    check t.betterForLast.len == 2
    # With a geocentric target the source has places as before.
    let back = ctx.newTransformer("EPSG:4267", "EPSG:4978")
    check back.betterIn([-99.0], [30.0]).len == 2

  test "no points: nothing to refuse":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:26914")
    let none = newSeq[float]()
    check t.betterIn(none, none).len == 0
    expect ValueError:
      discard t.betterIn([-99.0], none)
