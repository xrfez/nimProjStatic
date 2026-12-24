# The full operation search (every grid PROJ knows of counted as present)
# runs only when a report needs it, and changes nothing a transform does.

import std/[options, unittest]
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
