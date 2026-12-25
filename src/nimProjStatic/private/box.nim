import std/[math, options]

const edgeTolerance = 1e-9 # degrees

type LonLatBox* = object
  ## An area in degrees of longitude and latitude. `west > east` crosses the
  ## antimeridian.
  west*, south*, east*, north*: float

func normalLon*(lon: float): float =
  # The same place in -180..180; a value already there is kept.
  result = lon
  if result > 180 or result < -180:
    result = floorMod(result + 180, 360) - 180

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
