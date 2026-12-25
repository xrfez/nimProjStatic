# betterForLast: the better operations for the points of the last call, asked
# with no point, after they were changed in place.
#
# Seen to fail with each of these removed, one at a time: the errors for no
# points and for no place, and the check of the thread; what keeps a point out
# of the box (a latitude beyond 90, for a point that failed and for one PROJ
# passed on; numbers off the map; X, Y without Z, where it then reads a z that
# is not there) and what lets a refused one in; Z in the box; the height left
# out of a place; the side the points came in on, of a point and of arrays; all
# longitudes for a box round the world, also when only rounding tells, round the
# Earth's axis, and the world near its centre; and on a map the two margins, the
# poles, the world for an edge off the map, the way back that tells it, the
# point that tells a box off the map from no place, and the world for a sharp
# bend, in longitude and in latitude.

import std/[sequtils, strutils, unittest]
import nimProjStatic
import nimProjStatic/private/core # the count of full searches
import fixtures

const
  alaska = "NAD27 to NAD83 (2)"
  conus = "NAD27 to NAD83 (1)"
  canada = "NAD27 to NAD83 (4)"
  world = LonLatBox(west: -180, south: -90, east: 180, north: 90)

type Points = seq[(float, float)]

proc names(ops: seq[Operation]): seq[string] =
  ops.mapIt(it.name)

proc has(ops: seq[Operation], name: string): bool =
  # Not as one step from datum to datum of several.
  ops.anyIt(name in it.name.split(" + ") and "Inverse of NAD83 to" notin it.name)

proc refusal(t: Transformer): string =
  # betterForLast's ProjTransformError, "" when it answers.
  result = ""
  try:
    discard t.betterForLast
  except ProjTransformError as e:
    result = e.msg

proc run(t: Transformer, points: Points): Outcome {.discardable.} =
  var xs = points.mapIt(it[0])
  var ys = points.mapIt(it[1])
  result = t.transform(xs, ys)

proc nad27(projection: string): string =
  "+proj=" & projection & " +datum=NAD27 +type=crs"

const noPlaces = "cannot tell where any of the points of the last call"

suite "betterForLast":
  let ctx = newProjContext() # no grids

  test "every overload, there and back, from every kind of CRS":
    # About the same places in Texas in each source CRS; back from each target
    # CRS.
    let texas = LonLatBox(west: -99, south: 30, east: -98, north: 31)
    let wgs = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    let geocentric =
      [wgs.transform(Coord(x: -99.0, y: 30.0)), wgs.transform(Coord(x: -98.0, y: 31.0))]
    for (source, target, p, q) in [
      ("EPSG:4267", "EPSG:4269", Coord(x: -99.0, y: 30.0), Coord(x: -98.0, y: 31.0)),
      ("EPSG:26714", "EPSG:26914", Coord(x: 5e5, y: 33e5), Coord(x: 6e5, y: 34e5)),
      (
        "EPSG:4267+5703",
        "EPSG:4269",
        Coord(x: -99.0, y: 30.0),
        Coord(x: -98.0, y: 31.0),
      ),
      ("EPSG:4978", "EPSG:4267", geocentric[0], geocentric[1]),
    ]:
      checkpoint source
      let t = ctx.newTransformer(source, target)
      let back = ctx.newTransformer(target, source)
      let one = t.betterAt(p).names
      let backOne = back.betterAt(t.transform(p)).names
      let both = t.betterIn(texas).names
      let backBoth = back.betterIn(texas).names
      check one.len >= 2 and backOne.len >= 2
      discard t.transform(p)
      check t.betterForLast.names == one
      discard back.inverse(p)
      check back.betterForLast.names == backOne
      for overload in 0 .. 5:
        checkpoint $overload
        var used = [0'i16, 0]
        let epochs = [2020.0, 2020.0]
        template call(f: untyped, u: Transformer, wanted: seq[string]) =
          var xs = [p.x, q.x]
          var ys = [p.y, q.y]
          var zs = [p.z, q.z]
          let o =
            case overload
            of 0:
              u.f(xs, ys)
            of 1:
              u.f(xs, ys, used)
            of 2:
              u.f(xs, ys, zs)
            of 3:
              u.f(xs, ys, zs, used)
            of 4:
              u.f(xs, ys, zs, epochs)
            else:
              u.f(xs, ys, zs, epochs, used)
          check o.points == 2
          if overload < 2 and source == "EPSG:4978":
            check noPlaces in u.refusal # X, Y without Z
          else:
            check o.failed == 0
            check u.betterForLast.names == wanted

        call(transform, t, both)
        call(inverse, back, backBoth)

  test "no points: an error, not an empty list":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    check "no call before it" in t.refusal
    t.run(@[(-99.0, 30.0)])
    check t.betterForLast.has(conus)
    # A call refused for its arguments transformed nothing: the one before counts.
    var two = [-150.0, -150.0]
    var one = [61.0]
    expect ValueError:
      discard t.transform(two, one)
    check t.betterForLast.has(conus)
    t.run(@[])
    check "the last one had no points" in t.refusal
    t.run(@[(-99.0, 30.0)])
    check t.refusal == ""

  test "the last call, not the one before":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    t.run(@[(-99.0, 30.0)])
    discard t.transform(Coord(x: -150.0, y: 61.0))
    check t.betterForLast.has(alaska) and not t.betterForLast.has(conus)
    t.run(@[(-99.0, 30.0), (-98.0, 31.0)])
    check t.betterForLast.has(conus) and not t.betterForLast.has(alaska)
    discard t.inverse(Coord(x: -150.0, y: 61.0))
    check t.betterForLast.has(alaska) and not t.betterForLast.has(conus)

  test "points refused for want of a grid count":
    for (source, target, x, y) in [
      ("EPSG:4267", "EPSG:4269", -99.0, 30.0), ("EPSG:26714", "EPSG:26914", 5e5, 33e5)
    ]:
      checkpoint source
      let loose = ctx.newTransformer(source, target)
      let strict = ctx.newTransformer(source, target, onlyBest = true)
      let wanted = loose.betterAt(Coord(x: x, y: y)).names
      check wanted.len >= 2
      check strict.run(@[(x, y), (x, y)]).failed == 2
      check strict.betterForLast.names == strict.betterAt(Coord(x: x, y: y)).names
      check strict.betterForLast.len > 0
      expect ProjTransformError:
        discard strict.transform(Coord(x: x, y: y))
      check strict.betterForLast.len > 0
    # Refused for its area.
    let area = ctx.newTransformer("EPSG:4267", "EPSG:26714", refuseOutsideArea = true)
    let o = area.run(@[(10.0, 50.0)])
    check o.failed == 1 and o.outsideCrs == 1
    check area.refusal == ""

  test "points that are no place are left out":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let wanted = t.betterAt(Coord(x: -99.0, y: 30.0)).names
    # The last two: a result passed for its point, which a ballpark passes on.
    for (x, y) in [
      (NaN, 30.0),
      (-99.0, NaN),
      (Inf, 30.0),
      (-Inf, 30.0),
      (-99.0, Inf),
      (0.0, 200.0),
      (5e5, 5e3),
      (5e5, -5e3),
    ]:
      checkpoint $x & " " & $y
      for points in [
        @[(x, y), (-99.0, 30.0)],
        @[(-99.0, 30.0), (x, y)],
        @[(-99.0, 30.0), (x, y), (-99.0, 30.0)],
      ]:
        t.run(points)
        check t.betterForLast.names == wanted
      t.run(@[(x, y), (x, y)])
      check noPlaces in t.refusal
      try:
        discard t.transform(Coord(x: x, y: y))
      except ProjTransformError:
        discard
      check noPlaces in t.refusal
    t.run(@[(5e5, 5e3), (5e5, -5e3)]) # one beyond each pole
    check noPlaces in t.refusal
    # A NaN height moves no place.
    var xs = [-99.0]
    var ys = [30.0]
    var zs = [NaN]
    check t.transform(xs, ys, zs).failed == 1
    check t.betterForLast.names == wanted
    expect ProjTransformError:
      discard t.transform(Coord(x: -99.0, y: 30.0, z: NaN))
    check t.betterForLast.names == wanted
    # A projected source: finite numbers off the map.
    let utm = ctx.newTransformer("EPSG:26714", "EPSG:26914")
    let there = utm.betterAt(Coord(x: 5e5, y: 33e5)).names
    for points in [@[(1e30, 1e30), (5e5, 33e5)], @[(5e5, 33e5), (1e30, 1e30)]]:
      check utm.run(points).failed == 1
      check utm.betterForLast.names == there
    check utm.run(@[(1e30, 1e30), (2e30, 1e30)]).failed == 2
    check noPlaces in utm.refusal
    # The same between two maps that differ in the datum only: PROJ hands the
    # numbers on.
    let same = ctx.newTransformer("EPSG:26914", "EPSG:6343")
    check same.betterAnywhere.len > 0
    check same.run(@[(1e30, 1e30), (2e30, 2e30)]).failed == 0
    check noPlaces in same.refusal
    # Geocentric.
    let xyz = ctx.newTransformer("EPSG:4978", "EPSG:4267")
    let p =
      ctx.newTransformer("EPSG:4979", "EPSG:4978").transform(Coord(x: -99.0, y: 30.0))
    xs = [p.x]
    ys = [p.y]
    zs = [NaN]
    discard xyz.transform(xs, ys, zs)
    check noPlaces in xyz.refusal

  test "across the antimeridian and round the world, in degrees":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    for points in [
      @[(179.0, 52.0), (181.0, 53.0)],
      @[(-181.0, 52.0), (-179.0, 53.0)],
      @[(539.0, 52.0), (541.0, 53.0)],
    ]:
      t.run(points)
      check t.betterForLast.has(alaska) and not t.betterForLast.has(canada)
    # Written as 179 and -179, places between them are listed too.
    t.run(@[(179.0, 52.0), (-179.0, 53.0)])
    check t.betterForLast.has(alaska) and t.betterForLast.has(canada)
    # All round, and all but a rounding: the two ends wrap to one meridian.
    for (west, east) in [(-190.0, 170.0), (532.6677856083847, 892.6677856083846)]:
      t.run(@[(west, 30.0), (east, 31.0), (west + 1, 30.0)])
      check t.betterForLast.has(conus)

  test "across the antimeridian, on a map and from the Earth's centre":
    let t = ctx.newTransformer("EPSG:26701", "EPSG:26901") # UTM zone 1N, 177 W
    let geographic = ctx.newTransformer("EPSG:4267", "EPSG:26701")
    var xs = [179.0, -179.0]
    var ys = [52.0, 53.0]
    check geographic.transform(xs, ys).failed == 0
    discard t.transform(xs, ys)
    check t.betterForLast.has(alaska) and not t.betterForLast.has(canada)
    let wgs = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    let xyz = ctx.newTransformer("EPSG:4978", "EPSG:4267")
    xs = [179.0, -179.0]
    ys = [52.0, 53.0]
    var zs = [0.0, 0.0]
    discard wgs.transform(xs, ys, zs)
    discard xyz.transform(xs, ys, zs)
    let wanted =
      xyz.betterIn(LonLatBox(west: 178.9, south: 51.9, east: -178.9, north: 53.1))
    check wanted.len > 0
    check xyz.betterForLast.names == wanted.names

  test "from the Earth's centre: round the axis, and by Z":
    let wgs = ctx.newTransformer("EPSG:4979", "EPSG:4978")
    let xyz = ctx.newTransformer("EPSG:4978", "EPSG:4267")
    for places in [
      # The box holds the axis, and three of its sides are far from it: seen
      # from there its corners leave out the direction of the first point.
      @[(-150.0, 64.0), (0.0, 15.0), (-60.0, 15.0), (60.0, 15.0)],
      # Only Z tells the second from the first.
      @[(-150.0, 5.0), (-150.0, 64.0)],
      # Latitude is highest at the corner nearest to the axis.
      @[(-99.0, 30.0), (-60.0, 48.0), (-140.0, 48.0)],
    ]:
      var xs = places.mapIt(it[0])
      var ys = places.mapIt(it[1])
      var zs = places.mapIt(0.0)
      discard wgs.transform(xs, ys, zs)
      var wanted: seq[string]
      for i in 0 ..< xs.len:
        wanted.add xyz.betterAt(Coord(x: xs[i], y: ys[i], z: zs[i])).names
      check wanted.len > 0
      discard xyz.transform(xs, ys, zs)
      let got = xyz.betterForLast.names
      for name in wanted:
        check name in got

  test "near the Earth's centre: the whole world":
    # 30 to 100 km from it, where PROJ's latitude jumps to a pole.
    let xyz = ctx.newTransformer("EPSG:4978", "EPSG:4267")
    var xs = [-74757.0, 5857.0, -7606.0]
    var ys = [51030.0, 85851.0, 28054.0]
    var zs = [13489.0, -14021.0, 9915.0]
    check xyz.transform(xs, ys, zs).points == xs.len
    check xyz.betterForLast.names == xyz.betterIn(world).names

  test "a box on a map holds every point between its edges":
    # In each, one of the points has operations that would be missed without one
    # part of `sampledBox`.
    for (what, projection, points) in [
      (
        # The parallel is highest between two sampled points of the edge.
        "the margin of latitude",
        "laea +lat_0=50 +lon_0=-95",
        @[(0.0, -1110e3), (-652e3, -1743e3), (-905e3, -1494e3), (177e3, -1329e3)],
      ),
      (
        # The meridian is furthest east there.
        "the margin of longitude",
        "omerc +lat_0=35 +lonc=-80 +alpha=170 +gamma=0",
        @[(-1448382.0, 464304.0), (-1648382.0, 2964304.0), (-1648382.0, -2435696.0)],
      ),
      (
        "a pole within",
        "laea +lat_0=40 +lon_0=-125",
        @[(7920e3, 9630e3), (1520e3, -120e3), (-6350e3, -9300e3), (-1280e3, 2840e3)],
      ),
      (
        "edges partly off the map",
        "tmerc +approx +lon_0=-90",
        @[(4110e3, -8720e3), (-2800e3, 6870e3), (-490e3, 7230e3), (0.0, 3260e3)],
      ),
      (
        "edges wholly off the map",
        "tmerc +approx +lon_0=-90",
        @[(-2830e3, 4240e3), (-6400e3, 4940e3)],
      ),
    ]:
      checkpoint what
      let t = ctx.newTransformer(nad27(projection), "EPSG:4269")
      t.run(points)
      let got = t.betterForLast.names
      var needed = 0
      for (x, y) in points:
        try:
          for op in t.betterAt(Coord(x: x, y: y)).names:
            inc needed
            check op in got
        except ProjTransformError:
          discard # no place
      check needed > 0
      if "off the map" in what:
        check got == t.betterIn(world).names

  test "a bend too sharp for the samples: the whole world":
    # In each, two points of an edge's samples leave more than 10 degrees of the
    # line between their neighbours, in longitude or latitude: what the edge does
    # between them is not known.
    block longitude:
      # The box is far longer than the Earth. The first point, in Texas, is north
      # of all the samples see: the pole lies just outside the box between two.
      let
        stere = nad27("stere +lat_0=90 +lon_0=-100")
        t = ctx.newTransformer(stere, "EPSG:2277", allowOtherAxes = true)
      var xs =
        [5824544.485791563, -15701130202.822763, 71892731.30658332, 2156053.162843018]
      var ys =
        [7955224.4901755, -1632061886.3863268, -6717798.125790437, 45173714.08753342]
      discard t.inverse(Coord(x: xs[0], y: ys[0]))
      let wanted = t.betterForLast.names
      check wanted.len > 0
      check t.inverse(xs, ys).failed == 0
      let got = t.betterForLast.names
      for name in wanted:
        check name in got
    block longitudeAlone:
      let t = ctx.newTransformer(nad27("tmerc +approx +lon_0=-90"), "EPSG:2277")
      var xs = [127798210530.25844, -15583030415.468958, -518781.58399561717]
      var ys = [-58284082764.11893, -1070689874.2819937, 8222590.128220167]
      discard t.inverse(xs, ys)
      check t.betterForLast.names == t.betterIn(world).names
    block latitudeAlone:
      let t = ctx.newTransformer(nad27("merc +lon_0=-100"), "EPSG:3338")
      t.run(
        @[
          (-8905656.164141957, -88943645.12615979),
          (-8905645.032071752, 1684952.0213522483),
        ]
      )
      check t.betterForLast.names == t.betterIn(world).names

  test "grids are looked for where they were when the transformer was made":
    var own = newProjContext()
    let old = own.newTransformer("EPSG:4267", "EPSG:4269")
    old.run(@[(-99.0, 30.0)])
    own.addGridDirectory(gridDir)
    let before = fullSearches
    check old.betterForLast.has(conus)
    check fullSearches == before + 1
    let fresh = own.newTransformer("EPSG:4267", "EPSG:4269")
    fresh.run(@[(-99.0, 30.0)])
    check fresh.betterForLast.len == 0

when compileOption("threads"):
  var shared: ptr Transformer
  var refused: bool

  proc ask() {.thread.} =
    {.cast(gcsafe).}:
      try:
        discard shared[].betterForLast
      except ProjError as e:
        refused = e of ProjThreadError

  suite "betterForLast on another thread":
    test "is refused before anything else is looked at":
      let ctx = newProjContext()
      var t = ctx.newTransformer("EPSG:4267", "EPSG:4269") # no call before it
      shared = addr t
      var thread: Thread[void]
      createThread(thread, ask)
      joinThread(thread)
      check refused
