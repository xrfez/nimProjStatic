# Coordinates are x = east, y = north (and z = up) in degrees or the CRS's
# own linear unit; a CRS for which that would be false is refused unless
# asked for.

import std/[math, strutils, unittest]
import nimProjStatic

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
