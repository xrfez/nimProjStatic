# The full operation search (every grid PROJ knows of counted as present)
# runs only when a report needs it, and changes nothing a transform does. It
# sees the grid folders the context had when the transformer was made.
#
# Seen to fail: every report of the second suite, with the search in all
# folders; and with one part removed at a time in private/core: all folders put
# back after the search (at all, and when it raises), only the searched folders
# as search paths (a folder below one already named), their number in the check
# of where a file really lies (a link into a later folder), and in that of the
# path it is asked for by (a link in a later folder), the database opened again,
# and nothing done when no folder was added.

import std/[options, os, tempfiles, unittest]
import nimProjStatic
import nimProjStatic/private/core # the count of full searches
import fixtures

const pairs = [
  ("EPSG:4267", "EPSG:4269", -170.0, 20.0, 10.0, 75.0),
  ("EPSG:32039", "EPSG:2277", -3e6, 8e6, -2e6, 6e6),
  ("EPSG:4979", "EPSG:9518", -180.0, 180.0, -80.0, 80.0),
]

proc points(x0, x1, y0, y1: float): (seq[float], seq[float], seq[float]) =
  # Back and forth over a box, so that the operations change often.
  const n = 30
  for i in 0 ..< n:
    for j in 0 ..< n:
      let jj =
        if i mod 2 == 0:
          j
        else:
          n - 1 - j
      result[0].add x0 + (x1 - x0) * float(jj) / float(n - 1)
      result[1].add y0 + (y1 - y0) * float(i) / float(n - 1)
      result[2].add 10.0

proc names(ops: seq[Operation]): seq[string] =
  for op in ops:
    result.add op.name

suite "the full search on demand":
  test "making a transformer does not run it; the first report does, once":
    let ctx = newProjContext()
    let before = fullSearches
    let t = ctx.newTransformer("EPSG:4979", "EPSG:9518")
    discard t.transform(Coord(x: 10.0, y: 50.0, z: 100.0))
    check t.lastOutcome.ballpark == 1
    check t.lastUsedOperation.isSome
    check fullSearches == before
    check t.candidates.len > 1
    check fullSearches == before + 1
    discard t.betterAnywhere
    discard t.isBestAnywhere
    discard t.betterAt(Coord(x: 10.0, y: 50.0))
    check fullSearches == before + 1
    # Each report triggers it on a fresh transformer.
    for report in 0 .. 4:
      let u = ctx.newTransformer("EPSG:4267", "EPSG:4269")
      let n = fullSearches
      case report
      of 0:
        discard u.betterAnywhere
      of 1:
        discard u.isBestAnywhere
      of 2:
        discard u.missingGridsAnywhere
      of 3:
        discard u.betterAt(Coord(x: -99.0, y: 30.0))
      else:
        discard u.betterIn([-99.0], [30.0])
      check fullSearches == n + 1

  test "onlyBest runs it when the transformer is made":
    let before = fullSearches
    let t = newProjContext().newTransformer("EPSG:32039", "EPSG:2277", onlyBest = true)
    check fullSearches == before + 1
    discard t.candidates
    check fullSearches == before + 1

  test "lazy and eager give the same transforms, indices and reports":
    for grids in [newSeq[string](), @[gridDir]]:
      for (a, b, x0, x1, y0, y1) in pairs:
        let ctx = newProjContext(grids)
        let lazy = ctx.newTransformer(a, b)
        let eager = ctx.newTransformer(a, b)
        let eagerNames = eager.candidates.names # the full search first
        var (x1s, y1s, z1s) = points(x0, x1, y0, y1)
        var (x2s, y2s, z2s) = points(x0, x1, y0, y1)
        var used1 = newSeq[int16](x1s.len)
        var used2 = newSeq[int16](x2s.len)
        let o1 = lazy.transform(x1s, y1s, z1s, used1)
        let o2 = eager.transform(x2s, y2s, z2s, used2)
        check o1 == o2
        check used1 == used2
        check x1s == x2s and y1s == y2s and z1s == z2s
        # The indices handed out before the full search mean the same after.
        let lastName = lazy.lastUsedOperation.map(
          proc(o: Operation): string =
            o.name
        )
        let lazyNames = lazy.candidates.names
        check lazyNames == eagerNames
        for u in used1:
          if u >= 0:
            check lazy.candidates[u].available
        if used1[^1] >= 0:
          check some(lazy.candidates[used1[^1]].name) == lastName
        check lazy.betterAnywhere.names == eager.betterAnywhere.names
        # And transforms after it are the same as before it.
        var (x3s, y3s, z3s) = points(x0, x1, y0, y1)
        var used3 = newSeq[int16](x3s.len)
        check lazy.transform(x3s, y3s, z3s, used3) == o1
        check used3 == used1 and x3s == x1s and y3s == y1s

  test "the report after transforms equals the report before any":
    let ctx = newProjContext()
    let fresh = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let first = fresh.betterAnywhere.names
    let texas = fresh.betterAt(Coord(x: -99.0, y: 30.0)).names
    let used = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    var xs = [-99.0, 10.0, -150.0]
    var ys = [30.0, 50.0, 61.0]
    discard used.transform(xs, ys)
    check used.betterAnywhere.names == first
    check used.betterAt(Coord(x: -99.0, y: 30.0)).names == texas
    check used.candidates.names == fresh.candidates.names

  test "a failed full search raises at the call, and the next call tries again":
    when defined(nimProjStaticRunner):
      let t = newProjContext().newTransformer("EPSG:4267", "EPSG:4269")
      var xs = [-99.0, 10.0]
      var ys = [30.0, 50.0]
      var used: array[2, int16]
      let o = t.transform(xs, ys, used)
      failFullSearches = 2
      expect ProjOperationError:
        discard t.candidates
      expect ProjOperationError:
        discard t.isBestAnywhere
      check failFullSearches == 0
      check not t.isBestAnywhere # tried again, and worked
      check t.candidates[used[1]].name == t.lastUsedOperation.get.name
      var xs2 = [-99.0, 10.0]
      var ys2 = [30.0, 50.0]
      var used2: array[2, int16]
      check t.transform(xs2, ys2, used2) == o and used2 == used

const conus = "us_noaa_conus.tif"
let place = Coord(x: -98.0, y: 30.0)
const texas = LonLatBox(west: -100, south: 29, east: -97, north: 32)

type Report = enum
  candidatesReport
  betterAnywhereReport
  isBestAnywhereReport
  missingGridsReport
  betterInBoxReport
  betterInArraysReport
  betterAtReport

proc reported(t: Transformer, report: Report): (seq[Operation], seq[GridUse], bool) =
  # What `report` says; the parts it does not have stay empty.
  case report
  of candidatesReport:
    result[0] = t.candidates
  of betterAnywhereReport:
    result[0] = t.betterAnywhere
  of isBestAnywhereReport:
    result[2] = t.isBestAnywhere
  of missingGridsReport:
    result[1] = t.missingGridsAnywhere
  of betterInBoxReport:
    result[0] = t.betterIn(texas)
  of betterInArraysReport:
    result[0] = t.betterIn([place.x, -99.0], [place.y, 31.0])
  of betterAtReport:
    result[0] = t.betterAt(place)

proc nad83(ctx: ProjContext, area = none(LonLatBox)): Transformer =
  ctx.newTransformer("EPSG:4267", "EPSG:4269", area)

proc conusOf(t: Transformer): GridUse =
  # The conterminous-US grid as `candidates` lists it.
  result = GridUse()
  for op in t.candidates:
    for g in op.grids:
      if g.name == conus:
        return g

suite "a grid folder added after the transformer was made":
  setup:
    let tmp = createTempDir("nimproj", "_lazy")
    createDir(tmp / "first")
    createDir(tmp / "second")
  teardown:
    removeDir(tmp)

  test "each report is the one asked for before the folder was added":
    for damaged in [false, true]:
      if damaged:
        writeFile(tmp / "first" / conus, "")
      for report in Report:
        checkpoint $report & ", damaged: " & $damaged
        # In the world as a whole Alaska's grid is always missing.
        let area =
          if report == isBestAnywhereReport:
            some(texas)
          else:
            none(LonLatBox)
        var ctx = newProjContext([tmp / "first"])
        let before = ctx.nad83(area).reported(report)
        let t = ctx.nad83(area)
        ctx.addGridDirectory(gridDir)
        let same = t.reported(report) == before # (a failed check prints less)
        check same
        # That report is not the one of a transformer made now.
        let changed = ctx.nad83(area).reported(report) != before
        check changed
      let t = newProjContext([tmp / "first"]).nad83
      check t.betterAt(place).len == 4
      check t.conusOf.damaged == damaged

  test "a newer transformer uses the grid, before and after the old one's report":
    var ctx = newProjContext()
    let old = ctx.nad83
    let coarse = old.transform(place)
    ctx.addGridDirectory(gridDir)
    let folders = ctx.gridDirectories
    let newer = ctx.nad83
    # Not used before the report: PROJ opens a grid at the first point.
    let waiting = ctx.nad83
    let fine = newer.transform(place)
    check fine != coarse
    check newer.isBestAnywhere == false # Alaska's grid
    check newer.betterAt(place).len == 0
    check old.betterAt(place).len == 4
    check ctx.gridDirectories == folders and folders == @[gridDir]
    check old.transform(place) == coarse
    for t in [addr newer, addr waiting]:
      check t[].transform(place) == fine
      check t[].lastUsedOperation.get.grids[0].path == gridDir / conus
      check t[].betterAt(place).len == 0
    let made = ctx.nad83
    check made.transform(place) == fine
    check made.betterAt(place).len == 0

  test "the record of damaged files is that of all folders again":
    writeFile(tmp / "second" / conus, "")
    var ctx = newProjContext([tmp / "first"])
    let old = ctx.nad83
    ctx.addGridDirectory(tmp / "second")
    let newer = ctx.nad83
    let missing = old.conusOf
    check missing.name == conus and not missing.damaged and missing.path == ""
    check newer.conusOf.damaged
    check newer.conusOf.path == tmp / "second" / conus
    check ctx.state.damagedFiles == @[tmp / "second" / conus]

  test "a failed search leaves all folders in use":
    when defined(nimProjStaticRunner):
      var ctx = newProjContext()
      let old = ctx.nad83
      ctx.addGridDirectory(gridDir)
      failFullSearches = 1
      expect ProjOperationError:
        discard old.candidates
      let newer = ctx.nad83
      discard newer.transform(place)
      check newer.lastUsedOperation.get.grids.len == 1
      check newer.betterAt(place).len == 0
      check old.betterAt(place).len == 4 # tried again, in its own folders

  test "a file only the later folder makes readable stays missing":
    # Links, from either folder into the other.
    when defined(posix):
      let (first, second) = (tmp / "first", tmp / "second")
      copyFile(gridDir / conus, first / "whole.tif")
      copyFile(gridDir / conus, second / "whole.tif")
      for (link, file) in [(second / conus, first), (first / conus, second)]:
        checkpoint link
        createSymlink(file / "whole.tif", link)
        var ctx = newProjContext([first])
        let old = ctx.nad83
        ctx.addGridDirectory(second)
        check not old.conusOf.available
        check ctx.nad83.conusOf.path == link
        removeFile(link)

  test "a path in a later folder stays missing where it leads to an earlier one":
    # A PROJ string names a link in the later folder, or a file below it when
    # the folder itself is the link.
    when defined(posix):
      let first = tmp / "first"
      copyFile(gridDir / conus, first / "whole.tif")
      createSymlink(first / "whole.tif", tmp / "second" / "link.tif")
      createSymlink(first, tmp / "third")
      for path in [tmp / "second" / "link.tif", tmp / "third" / "whole.tif"]:
        checkpoint path
        proc byPath(ctx: ProjContext): Transformer =
          ctx.newTransformer(
            "+proj=longlat +ellps=clrk66 +nadgrids=" & path & " +type=crs", "EPSG:26714"
          )

        var ctx = newProjContext([first])
        let before = ctx.byPath.candidates
        let old = ctx.byPath
        ctx.addGridDirectory(path.parentDir)
        let same = old.candidates == before
        check same
        let changed = ctx.byPath.candidates != before # finds it
        check changed

  test "a folder added below one already named is not searched":
    # The grid lies there all along, inside the first folder: only the added
    # folder's own search path makes PROJ find it by name.
    createDir(tmp / "first" / "sub")
    for damaged in [false, true]:
      if damaged:
        writeFile(tmp / "first" / "sub" / conus, "")
      else:
        copyFile(gridDir / conus, tmp / "first" / "sub" / conus)
      for report in Report:
        checkpoint $report & ", damaged: " & $damaged
        let area =
          if report == isBestAnywhereReport:
            some(texas)
          else:
            none(LonLatBox)
        var ctx = newProjContext([tmp / "first"])
        let before = ctx.nad83(area).reported(report)
        let t = ctx.nad83(area)
        ctx.addGridDirectory(tmp / "first" / "sub")
        let same = t.reported(report) == before
        check same
        # To a transformer made now an empty file is a missing grid: whether
        # it is the best stays the same.
        if not (damaged and report == isBestAnywhereReport):
          let changed = ctx.nad83(area).reported(report) != before
          check changed
      var ctx = newProjContext([tmp / "first"])
      let old = ctx.nad83
      ctx.addGridDirectory(tmp / "first" / "sub")
      check old.betterAt(place).len == 4
      check not old.conusOf.damaged

  test "a grid asked for by its old name is looked for again":
    # PROJ remembers where it found such a file apart from its database.
    proc byOldName(ctx: ProjContext): Transformer =
      ctx.newTransformer(
        "+proj=longlat +ellps=clrk66 +nadgrids=conus +type=crs",
        "EPSG:26714",
        some(texas),
      )

    var ctx = newProjContext()
    let before = ctx.byOldName.candidates
    let old = ctx.byOldName
    ctx.addGridDirectory(gridDir)
    let now = ctx.byOldName.candidates # finds it
    let changed = now != before
    check changed
    let same = old.candidates == before
    check same
    let again = ctx.byOldName.candidates == now
    check again

  test "with no folder added a report asks PROJ for no grid again":
    writeFile(tmp / "first" / conus, "")
    let ctx = newProjContext([tmp / "first"])
    let (a, b) = (ctx.nad83, ctx.nad83)
    check a.conusOf.damaged
    removeFile(tmp / "first" / conus)
    check b.conusOf.damaged # PROJ remembers what it found
