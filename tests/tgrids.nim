# The reason this package exists: a better operation that PROJ cannot run for
# want of a grid is reported, never silently replaced.

import std/[math, options, strutils, unittest]
import nimProjStatic
import fixtures

const
  nad27 = "EPSG:32039" # NAD27 / Texas Central, US survey feet
  nad83 = "EPSG:2277"  # NAD83 / Texas Central (ftUS)
  conus = "us_noaa_conus.tif"

let point = Coord(x: 2_100_000.0, y: 500_000.0)

proc distanceMetres(a, b: Coord): float = metres(hypot(a.x - b.x, a.y - b.y))

suite "grids":
  test "a missing grid is detected and named":
    let ctx = newProjContext()
    let t = ctx.newTransformer(nad27, nad83)
    check not t.isBestAvailable
    check t.skippedBetter.len > 0
    for op in t.skippedBetter:
      check not op.available
      check not op.ballpark
      check op.accuracy.isSome and op.accuracy.get < 1.0
    var names: seq[string]
    for g in t.missingGrids:
      check not g.available
      check g.path == ""
      names.add g.name
    check conus in names
    for g in t.missingGrids:
      if g.name == conus:
        check g.url == "https://cdn.proj.org/" & conus
    # What PROJ falls back to is in the candidates, and is worse.
    discard t.transform(point)
    let used = t.lastUsedOperation.get
    check used.available
    check used.grids.len == 0
    check used.accuracy.isSome and used.accuracy.get >= 1.0
    var listed = false
    for c in t.candidates:
      if c.name == used.name:
        listed = true
    check listed

  test "with the grid, it is used and nothing is reported":
    let ctx = newProjContext([gridDir])
    let t = ctx.newTransformer(nad27, nad83)
    check t.isBestAvailable
    check t.missingGrids.len == 0
    discard t.transform(point)
    let used = t.lastUsedOperation.get
    check "NAD27 to NAD83 (1)" in used.name
    check used.accuracy == some(0.15)
    check used.grids.len == 1
    check used.grids[0].name == conus
    check used.grids[0].available
    check used.grids[0].path.endsWith(conus)

  test "the two differ by the fallback's error (2.18 m here)":
    let without = newProjContext().newTransformer(nad27, nad83).transform(point)
    let with = newProjContext([gridDir]).newTransformer(nad27, nad83).transform(point)
    let d = distanceMetres(without, with)
    check d > 2.0 and d < 2.4

  test "a grid directory added later serves new transformers":
    var ctx = newProjContext()
    let before = ctx.newTransformer(nad27, nad83)
    check not before.isBestAvailable
    ctx.addGridDirectory(gridDir)
    let after = ctx.newTransformer(nad27, nad83)
    check after.isBestAvailable
    let a = before.transform(point)
    let b = after.transform(point)
    check distanceMetres(a, b) > 2.0
    check "NAD27 to NAD83 (1)" in after.lastUsedOperation.get.name

  test "onlyBest refuses the fallback":
    let t = newProjContext().newTransformer(nad27, nad83, onlyBest = true)
    try:
      discard t.transform(point)
      fail()
    except ProjTransformError as e:
      check conus in e.msg or "nadcon5" in e.msg
    var xs = [point.x]
    var ys = [point.y]
    check t.transform(xs, ys) == 1
    # PROJ ranks NADCON5 (7) above NADCON (1), both stated at 0.15 m: with
    # only the NADCON grid, "only best" still refuses, naming the other grid.
    # isBestAvailable judges by stated accuracy and area, so it is satisfied.
    let withGrid = newProjContext([gridDir]).newTransformer(nad27, nad83,
      onlyBest = true)
    check withGrid.isBestAvailable
    try:
      discard withGrid.transform(point)
      fail()
    except ProjTransformError as e:
      check "us_noaa_nadcon5_nad27_nad83_1986_conus.tif" in e.msg

  test "an area of interest narrows what is reported":
    # NAD27 -> NAD83 over all North America: grids for Canada, Alaska ... are
    # missing too. Over Texas only the CONUS operations remain.
    let ctx = newProjContext([gridDir])
    let all = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    check not all.isBestAvailable
    var names: seq[string]
    for g in all.missingGrids:
      names.add g.name
    check "us_noaa_alaska.tif" in names
    let texas = ctx.newTransformer("EPSG:4267", "EPSG:4269",
      area = some(LonLatBox(west: -100.0, south: 29.0, east: -97.0, north: 32.0)))
    check texas.isBestAvailable
    check texas.candidates.len < all.candidates.len

  test "a transform that needs no grid reports nothing":
    let t = newProjContext().newTransformer("EPSG:4326", "EPSG:32614")
    check t.isBestAvailable
    check t.candidates.len >= 1
    check t.candidates[0].grids.len == 0
