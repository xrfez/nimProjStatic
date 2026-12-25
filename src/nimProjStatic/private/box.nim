import std/[math, options]

const
  edgeTolerance = 1e-9 # degrees
  earthRadius = 6_371_008.8 # metres, the mean radius

type LonLatBox* = object
  ## An area in degrees of longitude and latitude. `west > east` crosses the
  ## antimeridian.
  west*, south*, east*, north*: float

type InputBox* = object
  # The box of the points of one transform call, x, y, z as they came in; empty
  # until a point is in it. z counts for a geocentric CRS only.
  low*: array[3, float] = [Inf, Inf, Inf]
  high*: array[3, float] = [-Inf, -Inf, -Inf]

template extend(low, high: var float, v: float) =
  # At most two comparisons. Not for an empty range.
  if v < low:
    low = v
  elif v > high:
    high = v

template addTransformed*(b: var InputBox, x, y, z: float, maxY: float, hasZ: bool) =
  # Adds a point PROJ transformed (so its numbers are finite) to b, which is not
  # empty, unless y is beyond maxY: a latitude that is no place. y first: within
  # the y of b it need not be held against maxY.
  if y < b.low[1]:
    if y >= -maxY:
      b.low[1] = y
      extend(b.low[0], b.high[0], x)
  elif y > b.high[1]:
    if y <= maxY:
      b.high[1] = y
      extend(b.low[0], b.high[0], x)
  else:
    extend(b.low[0], b.high[0], x)
  if hasZ:
    extend(b.low[2], b.high[2], z)

func isEmpty*(b: InputBox): bool =
  # True also for the box of one point with a NaN.
  not (b.low[0] <= b.high[0] and b.low[1] <= b.high[1] and b.low[2] <= b.high[2])

func contains*(b: InputBox, p: array[3, float]): bool =
  result = true
  for i in 0 .. 2:
    if not (b.low[i] <= p[i] and p[i] <= b.high[i]):
      result = false

func add*(b: var InputBox, p: array[3, float]) =
  for i in 0 .. 2:
    b.low[i] = min(b.low[i], p[i])
    b.high[i] = max(b.high[i], p[i])

func normalLon*(lon: float): float =
  # The same place in -180..180; a value already there is kept.
  result = lon
  if result > 180 or result < -180:
    result = floorMod(result + 180, 360) - 180

func wrapped*(west, south, east, north: float): LonLatBox =
  # The box from west to east, which may be any longitudes with west <= east;
  # all longitudes when they go round the world, or so nearly that wrapping them
  # could make one of the two.
  result = LonLatBox(west: -180, south: south, east: 180, north: north)
  if east - west < 360 - edgeTolerance:
    result.west = normalLon(west)
    result.east = normalLon(east)

func parts*(b: LonLatBox): (LonLatBox, Option[LonLatBox]) =
  # b as one or two boxes that do not cross the antimeridian.
  if b.west <= b.east:
    (b, none(LonLatBox))
  else:
    (
      LonLatBox(west: b.west, south: b.south, east: 180, north: b.north),
      some(LonLatBox(west: -180, south: b.south, east: b.east, north: b.north)),
    )

func meets*(a, b: LonLatBox): bool =
  # Two boxes that do not cross the antimeridian share a point.
  a.west <= b.east and b.west <= a.east and a.south <= b.north and b.south <= a.north

func common*(a, b: LonLatBox): LonLatBox =
  # The intersection of two boxes that meet and do not cross the antimeridian.
  LonLatBox(
    west: max(a.west, b.west),
    south: max(a.south, b.south),
    east: min(a.east, b.east),
    north: min(a.north, b.north),
  )

func inside(p, a: LonLatBox): bool =
  # p within a, neither crossing the antimeridian.
  a.west <= p.west and p.east <= a.east and a.south <= p.south and p.north <= a.north

func covers*(a: LonLatBox, p: LonLatBox): bool =
  # a, which may cross the antimeridian, contains p, which does not.
  let (a1, a2) = parts(a)
  p.inside(a1) or (a2.isSome and p.inside(a2.get))

func within(b: LonLatBox, x, lat: float): bool =
  # b, which does not cross the antimeridian, contains x, lat; its edges count
  # as inside within edgeTolerance, which wrapping a longitude may miss by.
  b.west - edgeTolerance <= x and x <= b.east + edgeTolerance and
    b.south - edgeTolerance <= lat and lat <= b.north + edgeTolerance

func holds*(a: LonLatBox, lon, lat: float): bool =
  # a, which may cross the antimeridian, contains the point, edges included
  # (to edgeTolerance degrees). lon may be any finite longitude; 180 and -180
  # are one meridian.
  let x = normalLon(lon)
  let (a1, a2) = parts(a)
  result = a1.within(x, lat) or (a2.isSome and a2.get.within(x, lat))
  if 180 - abs(x) <= edgeTolerance:
    # The same meridian on the other side: 179.9999999999 is -180.0000000001.
    let other =
      if x > 0:
        x - 360
      else:
        x + 360
    result =
      result or a1.within(other, lat) or (a2.isSome and a2.get.within(other, lat))

func width(a: LonLatBox): float =
  # In degrees, west to east.
  if a.west <= a.east:
    a.east - a.west
  else:
    a.east - a.west + 360

func degreesOutside(a: LonLatBox, lon, lat: float): tuple[lon, lat: float] =
  # How far the point is west or east of a, the shorter way round, and how far
  # south or north of it; 0 for within.
  let fromWest = floorMod(lon - a.west, 360)
  result = (0.0, max(0.0, max(a.south - lat, lat - a.north)))
  if fromWest > a.width:
    result.lon = min(fromWest - a.width, 360 - fromWest)

func farOutside*(a: LonLatBox, lon, lat: float): bool =
  # The point is further west or east of a than a is wide, or further south or
  # north of it than a is high, in degrees.
  let gap = a.degreesOutside(lon, lat)
  gap.lon > a.width + edgeTolerance or gap.lat > a.north - a.south + edgeTolerance

func metresOutside*(a: LonLatBox, lon, lat: float): float =
  # The distance from a point outside a to its nearest edge, on a sphere: at
  # most 0.6 % off the ellipsoid's. A latitude beyond a pole, which is no
  # place, adds its excess to the pole's distance.
  let gap = degToRad(a.degreesOutside(lon, lat).lon)
  let p = degToRad(clamp(lat, -90.0, 90.0))
  let south = degToRad(a.south)
  let north = degToRad(a.north)
  template haversine(edgeLat: float): float =
    # to edgeLat on the meridian of a that is nearest to the point
    sin((p - edgeLat) / 2) ^ 2 + cos(p) * cos(edgeLat) * sin(gap / 2) ^ 2

  var least = min(haversine(south), haversine(north))
  # A west or east edge can be nearest between its corners.
  let closest = arctan2(sin(p), cos(p) * cos(gap))
  if south < closest and closest < north:
    least = min(least, haversine(closest))
  earthRadius * (2 * arcsin(sqrt(least)) + degToRad(max(0.0, abs(lat) - 90)))
