import std/[math, unittest]
import nimProjStatic

proc grid(n: int, lon0, lat0: float): (seq[float], seq[float]) =
  var xs = newSeq[float](n)
  var ys = newSeq[float](n)
  for i in 0 ..< n:
    xs[i] = lon0 + 6.0 * float(i mod 100) / 100.0
    ys[i] = lat0 + 10.0 * float(i div 100) / float(max(1, n div 100))
  (xs, ys)

suite "arrays":
  let ctx = newProjContext()

  test "the array form equals the point form":
    # The datum change's inverse is not exact: 1 mm (0.003 ftUS) back.
    for (s, d, tol) in [
      ("EPSG:4326", "EPSG:32614", 1e-9), ("EPSG:32039", "EPSG:2277", 3e-3)
    ]:
      let t = ctx.newTransformer(s, d)
      var (xs, ys) =
        if s == "EPSG:4326":
          grid(1000, -102.0, 25.0)
        else:
          grid(1000, 0.0, 0.0)
      if s != "EPSG:4326":
        for i in 0 ..< xs.len:
          xs[i] = 2_000_000.0 + 1000.0 * xs[i]
          ys[i] = 400_000.0 + 1000.0 * ys[i]
      let x0 = xs
      let y0 = ys
      check t.transform(xs, ys).failed == 0
      for i in 0 ..< xs.len:
        let p = t.transform(Coord(x: x0[i], y: y0[i]))
        check p.x == xs[i]
        check p.y == ys[i]
      check t.inverse(xs, ys).failed == 0
      for i in 0 ..< xs.len:
        check abs(xs[i] - x0[i]) < tol
        check abs(ys[i] - y0[i]) < tol

  test "with heights":
    let t = ctx.newTransformer("EPSG:4979", "EPSG:4978") # to geocentric
    var xs = @[0.0, 90.0]
    var ys = @[0.0, 0.0]
    var zs = @[100.0, 0.0]
    check t.transform(xs, ys, zs).failed == 0
    check abs(xs[0] - 6_378_237.0) < 1e-6 # equatorial radius + 100 m
    check abs(ys[1] - 6_378_137.0) < 1e-6
    let p = t.transform(Coord(x: 0.0, y: 0.0, z: 100.0))
    check p.x == xs[0] and p.y == ys[0] and p.z == zs[0]
    check t.inverse(xs, ys, zs).failed == 0
    check abs(zs[0] - 100.0) < 1e-6

  test "points that fail are counted and set to Inf, the others are done":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var xs = [-99.0, 0.0, NaN, -99.0, Inf]
    var ys = [0.0, 200.0, 0.0, 10.0, 0.0]
    check t.transform(xs, ys).failed == 3
    check abs(xs[0] - 500_000.0) < 1e-6
    check xs[1] == Inf and ys[1] == Inf
    check xs[2].isNaN or xs[2] == Inf
    check abs(xs[3] - 500_000.0) < 1e-6
    check xs[4] == Inf

  test "lengths must agree; empty arrays are fine":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var a = [1.0, 2.0]
    var b = [1.0]
    var c: seq[float]
    expect ValueError:
      discard t.transform(a, b)
    expect ValueError:
      discard t.transform(a, a, b)
    expect ValueError:
      discard t.inverse(a, a, c)
    var e1, e2, e3: seq[float]
    check t.transform(e1, e2).points == 0
    check t.transform(e1, e2, e3).points == 0

  test "a single point in arrays of one":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var xs = [-99.0]
    var ys = [10.0]
    check t.transform(xs, ys).failed == 0
    let p = t.transform(Coord(x: -99.0, y: 10.0))
    check xs[0] == p.x and ys[0] == p.y

  test "a million points":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    var (xs, ys) = grid(1_000_000, -102.0, 25.0)
    check t.transform(xs, ys).failed == 0
    check xs[0] > 0 and ys[^1] > 0
