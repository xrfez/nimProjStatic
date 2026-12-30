## Bounds use PROJ's sampled extrema and report the samples through the point path.
## Seen to fail without Bounds, and with the finite edge, reversed edge, density,
## native status, unavailable wrap, prior operation, failed sample, area refusal,
## pole containment, interior sampling, valid place and longitude result checks removed.
## Also seen to fail with the early failure records, split advice, and sample diagnostics
## removed, with the west and south walks swapped, with a different PROJ version pin,
## and with the outcome overwritten on ValueError.
## Also seen to fail with the refused-rectangle count (native status and longitude
## exits) removed, with the pole and crossing names and the split advice reverted,
## with a crossing longitude below -180 left unwrapped, and with the refused-
## rectangle cause or its clearing in each writer removed.

import std/[math, options, strutils, unittest]
import nimProjStatic
from nimProjStatic/private/abi import ProjVersion

proc checkBounds(actual, expected: Bounds, tolerance: float) =
  for (a, e) in [
    (actual.minX, expected.minX),
    (actual.minY, expected.minY),
    (actual.maxX, expected.maxX),
    (actual.maxY, expected.maxY),
  ]:
    check abs(a - e) <= tolerance

suite "transformed bounds":
  let ctx = newProjContext()

  test "the replay was checked against this version of PROJ":
    checkpoint "Compare the order and positions of the pole probes, perimeter, " &
      "and interior samples in the replay and proj_trans_bounds."
    check ProjVersion == "9.9.1"

  test "PROJ's spherical Lambert azimuthal equal-area fixture":
    let t = ctx.newTransformer(
      "EPSG:4326",
      "+proj=laea +lat_0=45 +lon_0=-100 +a=6370997 +b=6370997 +units=m +type=crs",
    )
    let box = Bounds(minX: -120, minY: 40, maxX: -80, maxY: 64)
    let expected = Bounds(
      minX: -1684649.413, minY: -555777.792, maxX: 1684649.413, maxY: 2234551.186
    )
    checkBounds(t.transformBounds(box, densify = 100), expected, 1)
    check abs(t.transformBounds(box, densify = 0).minY - (-350356.814)) < 1
    check t.lastOutcome.points == 4

  test "PROJ's New Zealand antimeridian fixture, in both directions":
    let t = ctx.newTransformer("EPSG:4167", "EPSG:3851")
    let box = Bounds(minX: 160.6, minY: -55.95, maxX: -171.2, maxY: -25.88)
    let projected = t.transformBounds(box)
    checkBounds(
      projected,
      Bounds(minX: 1722483.900, minY: 5228058.614, maxX: 4624385.495, maxY: 8692574.545),
      1,
    )
    checkBounds(
      t.inverseBounds(projected),
      Bounds(
        minX: 153.2799922, minY: -56.7471249, maxX: -162.1813873, maxY: -24.6148194
      ),
      1e-6,
    )
    check t.lastOutcome.points == 88

  test "PROJ's north and south pole fixtures":
    let box = Bounds(
      minX: -1371213.763, minY: -1405880.717, maxX: 5371213.763, maxY: 5405880.717
    )
    for code in ["EPSG:32661", "EPSG:32761"]:
      expect ProjAxisError:
        discard ctx.newTransformer("EPSG:4326", code)
      let t = ctx.newTransformer("EPSG:4326", code, allowOtherAxes = true)
      let north = code == "EPSG:32661"
      let cap = Bounds(
        minX: -180,
        minY: (if north: 60.0 else: -90.0),
        maxX: 180,
        maxY: (if north: 90.0 else: -60.0),
      )
      checkBounds(t.transformBounds(cap), box, 1)
      let result = t.inverseBounds(box)
      check result.minX == -180 and result.maxX == 180
      check (if north: result.maxY == 90 else: result.minY == -90)
      check abs((if north: result.minY else: -result.maxY) - 48.656) < 0.001
      check t.lastOutcome.points == 529 # 528 perimeter/grid samples and the pole

  test "round trip and exact array outcome in both directions":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3857", onlyBest = true)
    let box = Bounds(minX: -100, minY: 30, maxX: -98, maxY: 32)
    let projected = t.transformBounds(box, densify = 2)
    let forward = t.lastOutcome
    var xs = [
      -100.0,
      -100,
      -100,
      -100,
      -100 + 2.0 / 3,
      -100 + 4.0 / 3,
      -98,
      -98,
      -98,
      -98,
      -98 - 2.0 / 3,
      -98 - 4.0 / 3,
      -100,
      -100 + 2.0 / 3,
      -100 + 4.0 / 3,
    ]
    var ys = [
      32.0,
      32 - 2.0 / 3,
      32 - 4.0 / 3,
      30,
      30,
      30,
      30,
      30 + 2.0 / 3,
      30 + 4.0 / 3,
      32,
      32,
      32,
      30 + 2.0 / 3,
      30 + 2.0 / 3,
      30 + 2.0 / 3,
    ]
    check forward.points == 15 and forward.isClean
    check forward == t.transform(xs, ys)
    checkBounds(t.inverseBounds(projected, densify = 2), box, 1e-10)
    let backward = t.lastOutcome
    check backward == t.inverse(xs, ys)
    check t.lastUsedOperation.isSome

  test "invalid input and failed edges":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let b = Bounds(minX: -101, minY: 29, maxX: -97, maxY: 31)
    let point = Coord(x: -99, y: 30)
    let projected = t.transform(point)
    let previous = t.lastOutcome
    for densify in [-1, 10_001]:
      expect ValueError:
        discard t.transformBounds(b, densify)
    expect ValueError:
      discard t.transformBounds(Bounds(minX: -101, minY: 31, maxX: -97, maxY: 29))
    expect ValueError:
      discard t.inverseBounds(Bounds(minX: 2, minY: 0, maxX: 1, maxY: 1))
    check t.lastOutcome == previous
    for invalid in [Inf, NegInf, NaN]:
      for edge in 0 .. 3:
        var box = b
        case edge
        of 0:
          box.minX = invalid
        of 1:
          box.minY = invalid
        of 2:
          box.maxX = invalid
        else:
          box.maxY = invalid
        for forward in [true, false]:
          discard (if forward: t.transform(point) else: t.inverse(projected))
          require t.lastOutcome.isClean and t.lastUsedOperation.isSome
          try:
            discard (if forward: t.transformBounds(box) else: t.inverseBounds(box))
            check false
          except ProjTransformError as e:
            check "an edge is not a finite number" in e.msg
          check t.lastOutcome == Outcome(points: 1, failed: 1, operation: -1)
          check not t.lastOutcome.isClean
          check t.lastUsedOperation.isNone
          expect ProjTransformError:
            discard t.betterForLast
    let gnomonic = ctx.newTransformer("OGC:CRS84", "ESRI:102036")
    try:
      discard
        gnomonic.transformBounds(Bounds(minX: -180, minY: -90, maxX: 180, maxY: 1.3))
      check false
    except ProjTransformError as e:
      check "at (-180.0, 1.3)" in e.msg
      check "23 of 528 samples" in e.msg
    check gnomonic.lastOutcome.failed > 0
    check gnomonic.lastOutcome.failed < gnomonic.lastOutcome.points
    check not gnomonic.lastOutcome.isClean

  test "area, ballpark and onlyBest use the transformer options":
    let b = Bounds(minX: -97, minY: 30, maxX: -95, maxY: 31)
    let utm = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    let projected = utm.transformBounds(b)
    check utm.lastOutcome.outsideCrs > 0 and utm.lastOutcome.isClean
    let strict = ctx.newTransformer("EPSG:4326", "EPSG:32614", refuseOutsideArea = true)
    try:
      discard strict.transformBounds(b, densify = 3)
      check false
    except ProjTransformError as e:
      check "at (-95.5, 30.0)" in e.msg
      check "9 of 24 samples" in e.msg
      check "WGS 84 / UTM zone 14N (EPSG:32614)" in e.msg
      check "refused: refuseOutsideArea" in e.msg
    check strict.lastOutcome.failed == strict.lastOutcome.outsideCrs
    check strict.lastOutcome.failed > 0
    try:
      discard strict.inverseBounds(projected)
      check false
    except ProjTransformError as e:
      check "cannot transform bounds backwards at (" in e.msg
      check "of 528 samples" in e.msg
      check "WGS 84 / UTM zone 14N (EPSG:32614)" in e.msg
    check strict.lastOutcome.outsideCrs > 0

    let europe = Bounds(minX: 9, minY: 49, maxX: 11, maxY: 51)
    let lax = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    discard lax.transformBounds(europe)
    check lax.lastOutcome.ballpark == lax.lastOutcome.points
    check not lax.lastOutcome.isClean
    let noBallpark = ctx.newTransformer("EPSG:4267", "EPSG:4269", allowBallpark = false)
    for forward in [true, false]:
      try:
        if forward:
          discard noBallpark.transformBounds(europe)
        else:
          discard noBallpark.inverseBounds(europe)
        check false
      except ProjTransformError as e:
        check "at (9.0, 51.0)" in e.msg
        check "528 of 528 samples" in e.msg
        check "refused: allowBallpark = false" in e.msg
      check noBallpark.lastOutcome.failed == noBallpark.lastOutcome.outsideArea
      check noBallpark.lastOutcome.failed > 0

    let best = ctx.newTransformer("EPSG:32039", "EPSG:2277", onlyBest = true)
    let texasTransformer = ctx.newTransformer("EPSG:32039", "EPSG:2277")
    let texas = Bounds(minX: 2100000, minY: 500000, maxX: 2101000, maxY: 501000)
    let texasTarget = texasTransformer.transformBounds(texas)
    for forward in [true, false]:
      try:
        if forward:
          discard best.transformBounds(texas)
        else:
          discard best.inverseBounds(texasTarget)
        check false
      except ProjTransformError as e:
        let input = if forward: texas else: texasTarget
        check "at (" & $input.minX & ", " & $input.maxY & ")" in e.msg
        let points = $best.lastOutcome.points
        check points & " of " & points & " samples" in e.msg
        check "us_noaa_" in e.msg
      check best.lastOutcome.failed == best.lastOutcome.points
      check not best.lastOutcome.isClean

  test "refused samples name the pole and a crossing longitude as given":
    let pole =
      ctx.newTransformer("EPSG:4326", "EPSG:3035").transform(Coord(x: 0.0, y: 90.0))
    let polar = ctx.newTransformer("EPSG:4326", "EPSG:3035", refuseOutsideArea = true)
    let around = Bounds(
      minX: pole.x - 1e6, minY: pole.y - 1e6, maxX: pole.x + 1e6, maxY: pole.y + 1e6
    )
    try:
      discard polar.inverseBounds(around)
      check false
    except ProjTransformError as e:
      check "backwards at the pole (longitude 0.0, latitude 90.0)" in e.msg
    let utm = ctx.newTransformer("EPSG:4326", "EPSG:32660", refuseOutsideArea = true)
    try:
      discard utm.transformBounds(Bounds(minX: 175, minY: 10, maxX: -175, maxY: 12), 3)
      check false
    except ProjTransformError as e:
      check "at (-177.5, 10.0)" in e.msg
      check "9 of 24 samples" in e.msg

    let ortho = ctx.newTransformer(
      "EPSG:4326", "+proj=ortho +lat_0=-45 +lon_0=-10 +type=crs", allowOtherAxes = true
    )
    try:
      discard
        ortho.transformBounds(Bounds(minX: 150, minY: -60, maxX: -150, maxY: -44.9), 11)
      check false
    except ProjTransformError as e:
      check "at (170.0, -44.9)" in e.msg

  test "ten pairs agree with independent sampling of 1000 positions per edge":
    for (source, target, x, y) in [
      ("EPSG:4326", "EPSG:3857", -100.0, 30.0),
      ("EPSG:4326", "EPSG:32614", -100.0, 30.0),
      ("EPSG:4326", "EPSG:32756", 151.0, -34.0),
      ("EPSG:4326", "EPSG:3035", 8.0, 48.0),
      ("EPSG:4326", "EPSG:2154", 2.0, 47.0),
      ("EPSG:4326", "EPSG:27700", -3.0, 52.0),
      ("EPSG:4326", "EPSG:2263", -74.1, 40.6),
      ("EPSG:4326", "EPSG:3347", -110.0, 52.0),
      ("EPSG:4326", "EPSG:5070", -96.1, 40.0),
      ("EPSG:4326", "EPSG:6933", 18.0, 63.0),
    ]:
      checkpoint target
      let t = ctx.newTransformer(source, target)
      let b = Bounds(minX: x, minY: y, maxX: x + 0.2, maxY: y + 0.2)
      let projected = t.transformBounds(b, densify = 100)
      for forward in [true, false]:
        let
          input = if forward: b else: projected
          actual =
            if forward:
              projected
            else:
              t.inverseBounds(projected, densify = 100)
        var xs, ys: array[4000, float]
        for i in 0 ..< 1000:
          let f = float(i) / 999
          let sampleX = input.minX * (1 - f) + input.maxX * f
          let sampleY = input.minY * (1 - f) + input.maxY * f
          xs[i] = input.minX
          xs[1000 + i] = input.maxX
          xs[2000 + i] = sampleX
          xs[3000 + i] = sampleX
          ys[i] = sampleY
          ys[1000 + i] = sampleY
          ys[2000 + i] = input.minY
          ys[3000 + i] = input.maxY
        let o =
          if forward:
            t.transform(xs, ys)
          else:
            t.inverse(xs, ys)
        check o.failed == 0
        checkBounds(
          actual,
          Bounds(minX: min(xs), minY: min(ys), maxX: max(xs), maxY: max(ys)),
          (if forward: 0.1 else: 1e-6),
        )

  test "PROJ's rectangle beyond the global longitude extent":
    let t = ctx.newTransformer("EPSG:6933", "EPSG:4326")
    let x = 17367531.3203125
    let y = 7314541.19921875
    checkBounds(
      t.transformBounds(Bounds(minX: -x, minY: -y, maxX: x, maxY: y)),
      Bounds(minX: -180, minY: -85.044599411, maxX: 180, maxY: 85.044599411),
      1e-7,
    )

  test "bounds accuracy includes the mixed operations and missing grids":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let northAmerica = Bounds(minX: -100, minY: 30, maxX: -97, maxY: 51)
    discard t.transformBounds(northAmerica)
    check t.lastOutcome.mixed
    check t.lastOutcome.operation == -1
    check t.lastOutcome.worstAccuracy.isSome
    check t.betterForLast.missingGrids.len > 0

  test "geographic identity preserves a crossing box":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:4326")
    let box = Bounds(minX: 19.57, minY: 35.14, maxX: -168.97, maxY: 81.91)
    check t.transformBounds(box) == box
    check t.lastOutcome.points == 88
    check t.inverseBounds(box) == box
    check t.lastOutcome.isClean
    let ordinary = Bounds(minX: 1, minY: 2, maxX: 3, maxY: 4)
    check t.transformBounds(ordinary) == ordinary
    check t.lastOutcome.points == 88

  test "PROJ rejects too few samples for a geographic result":
    let t = ctx.newTransformer("EPSG:3857", "EPSG:4326")
    try:
      discard
        t.transformBounds(Bounds(minX: 0, minY: 0, maxX: 10, maxY: 10), densify = 1)
      check false
    except ProjTransformError as e:
      check "densify" in e.msg
    check t.lastOutcome.failed == 1 and t.lastOutcome.points == 9
    check not t.lastOutcome.isClean

  test "a previous ballpark identity cannot make the next box an identity":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    discard t.transform(Coord(x: 10, y: 50))
    check t.lastOutcome.ballpark == 1
    let texas = Bounds(minX: -100, minY: 30, maxX: -97, maxY: 32)
    let fresh = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let actual = t.transformBounds(texas)
    checkBounds(actual, fresh.transformBounds(texas), 1e-10)
    check abs(actual.minX - texas.minX) > 1e-5
    check t.lastOutcome == fresh.lastOutcome

  test "an unavailable onlyBest operation does not poison the next rectangle":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269", onlyBest = true)
    expect ProjTransformError:
      discard t.transformBounds(Bounds(minX: -100, minY: 30, maxX: -97, maxY: 32))
    let europe = Bounds(minX: 9, minY: 49, maxX: 11, maxY: 51)
    check t.transformBounds(europe) == europe
    check t.lastOutcome.ballpark == t.lastOutcome.points

  test "PROJ's unrolled longitude from a mixed operation is refused":
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    let alaska = Bounds(minX: 170, minY: 52, maxX: -155, maxY: 64)
    expect ProjTransformError:
      discard t.transformBounds(alaska)
    check t.lastOutcome.mixed and t.lastOutcome.ballpark > 0
    check t.lastOutcome.failed == 1 and not t.lastOutcome.isClean

  test "a wrapped input PROJ cannot recognize is refused":
    for forward in [true, false]:
      let t = ctx.newTransformer("EPSG:4326", "EPSG:7844")
      var xs, ys: array[0, float]
      # An empty transform records a clean outcome without selecting an operation.
      require t.transform(xs, ys).isClean
      let box = Bounds(minX: 170, minY: 40, maxX: -170, maxY: 50)
      try:
        discard (if forward: t.transformBounds(box) else: t.inverseBounds(box))
        check false
      except ProjTransformError as e:
        check "PROJ cannot sample this wrapped input" in e.msg
        check "Split it at 180 degrees and call once for each side" in e.msg
      check t.lastOutcome == Outcome(points: 1, failed: 1, operation: -1)
      check not t.lastOutcome.isClean
      try:
        discard t.betterForLast
        check false
      except ProjTransformError as e:
        check "the last call refused its rectangle" in e.msg
        check "NaN" notin e.msg and "beyond 90" notin e.msg

  test "a later call replaces a refused rectangle as the cause for betterForLast":
    proc noPlaceCause(t: Transformer): string =
      try:
        discard t.betterForLast
      except ProjTransformError as e:
        result = e.msg

    proc refusedWrapped(): Transformer =
      result = ctx.newTransformer("EPSG:4326", "EPSG:7844")
      expect ProjTransformError:
        discard
          result.transformBounds(Bounds(minX: 170, minY: 40, maxX: -170, maxY: 50))

    let point = refusedWrapped()
    try:
      discard point.transform(Coord(x: NaN, y: 50.0))
    except ProjTransformError:
      discard
    check "NaN" in point.noPlaceCause and
      "refused its rectangle" notin point.noPlaceCause
    let arrays = refusedWrapped()
    var xs = [NaN]
    var ys = [50.0]
    discard arrays.transform(xs, ys)
    check "NaN" in arrays.noPlaceCause and
      "refused its rectangle" notin arrays.noPlaceCause
    let box = refusedWrapped()
    discard box.transformBounds(Bounds(minX: 1, minY: 91, maxX: 2, maxY: 92))
    check "beyond 90" in box.noPlaceCause and
      "refused its rectangle" notin box.noPlaceCause

  test "geocentric input without Z and impossible latitudes are no place for betterForLast":
    let xyz = ctx.newTransformer("EPSG:4978", "EPSG:4978")
    let geo = ctx.newTransformer("EPSG:4326", "EPSG:4326")
    discard xyz.transformBounds(Bounds(minX: 6e6, minY: 100, maxX: 6.1e6, maxY: 120))
    discard geo.transformBounds(Bounds(minX: 1, minY: 91, maxX: 2, maxY: 92))
    expect ProjTransformError:
      discard xyz.betterForLast
    expect ProjTransformError:
      discard geo.betterForLast

  test "projected output does not count pole probes":
    let t = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    discard t.transformBounds(Bounds(minX: -1, minY: -1, maxX: 1, maxY: 1))
    check t.lastOutcome.points == 528
