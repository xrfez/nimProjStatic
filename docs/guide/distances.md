# Distances and directions

Two questions: how far is it on the ellipsoid, between places given as longitude and latitude
(`geodesic`, `geodesicPoint`), and how does a distance on a map compare with that
(`scaleFactors`).

## How far, and in which direction

```nim
import nimProjStatic

let ctx = newProjContext()
let wgs84 = ctx.newCrs("EPSG:4326")

# x is longitude, y latitude, in degrees, whatever the CRS's axis order.
let austin = Coord(x: -97.74, y: 30.27)
let london = Coord(x: -0.13, y: 51.51)
let g = wgs84.geodesic(austin, london)

echo g.distance / 1000, " km"
echo "leaving Austin towards ", g.azimuth1, " degrees from true north"
echo "arriving in London towards ", g.azimuth2

doAssert abs(g.distance - 7_926_729.0) < 1.0
doAssert g.azimuth1 > 0 and g.azimuth1 < 90 # north-east
doAssert g.azimuth2 > 90 and g.azimuth2 < 180 # south-east
```

This is the geodesic, the shortest line on the ellipsoid: it leaves to the north-east and
arrives heading south-east. Both azimuths are the direction of travel; the way back from London
starts at `azimuth2 + 180`.

## The point so far in that direction

```nim
import nimProjStatic

let ctx = newProjContext()
let wgs84 = ctx.newCrs("EPSG:4326")

# 10 km from the place, due east (azimuth 90 degrees).
let start = Coord(x: -97.74, y: 30.27)
let p = wgs84.geodesicPoint(start, 90.0, 10_000.0)
echo p.x, " ", p.y

doAssert abs(wgs84.geodesic(start, p).distance - 10_000.0) < 0.001
doAssert p.x > start.x and abs(p.y - start.y) < 0.001
```

What to know about both:

- **A geographic CRS is needed**: 2D, 3D, a compound CRS over one, or a bound one. With points in
  a map's x and y, transform them to a geographic CRS first. A projected, geocentric or vertical
  CRS, a planetocentric one (its latitude is not the geodetic one) and a derived one (a rotated
  pole) raise `ValueError`, as do a NaN or infinite number and a latitude beyond 90 degrees.
- **On the ellipsoid, not at height**, and not the distance on a map.
- **Longitude counts from the CRS's prime meridian** (Paris in EPSG:4807), in degrees also where
  the CRS states grads.
- **East is positive for x, north for y**, also where the CRS counts longitude west (IAU_2015:49901,
  Mars Ographic): there `x` runs east, the opposite way to the value that CRS states.
- **The same point twice** gives a distance of 0 apart from rounding, and azimuths that
  say nothing. Between **opposite points** several lines are equally short; the azimuths
  are those of one of them.

## Distance on the map to distance on the ground

The distance between two points of a projected CRS is a distance on its map. On the ground it
is a little longer or shorter: `scaleFactors` says by how much, at a place. It also says how far
grid north (+y) is turned from true north.

### The example

```nim
import std/math
import nimProjStatic

let ctx = newProjContext()
let crs = ctx.newCrs("EPSG:2277") # NAD83 / Texas Central, US survey feet

# Longitude and latitude in degrees, on the CRS's own datum.
let f = crs.scaleFactors(-97.7, 30.3)

# 1000 US survey feet measured on the map, in the same unit on the ellipsoid.
# The CRS is conformal (Lambert), so one factor serves every direction.
let onTheGround = 1000.0 / f.meridional

echo "scale ", f.meridional, ", area scale ", f.areal
echo "1000 ft on the map are ", onTheGround, " ft on the ellipsoid"
echo "grid north is ", f.convergence, " degrees east of true north"

doAssert abs(f.meridional - 0.999956) < 1e-6
doAssert abs(onTheGround - 1000.044) < 0.001
doAssert abs(f.convergence - 1.356) < 0.001
```

It prints a scale of 0.999956: 1000 ft on this map are 1000.044 ft on the ellipsoid there. The
convergence is 1.356 degrees, so a line with a grid azimuth of 90 degrees has a true azimuth of
91.356 degrees (true azimuth = grid azimuth + convergence).

### What the numbers are

| Field | Meaning |
|---|---|
| `meridional` | map distance over ellipsoid distance, north-south; 1.0 = true |
| `parallel` | the same, east-west |
| `areal` | map area over ellipsoid area |
| `convergence` | degrees, grid north from true north, positive when grid north is east of it |

`meridional` and `parallel` are equal in a conformal projection (transverse Mercator, UTM,
Lambert conformal). In others (an equal-area one such as EPSG:3035) they differ, and the scale
of a line depends on its direction: these two numbers alone do not give it.

### What can go wrong

- **The height is not in it.** A factor is between the map and the ellipsoid. A distance
  measured on ground high above the ellipsoid is longer than the ellipsoid distance, by about
  1 part in 6400 per kilometre of height; correct for that yourself.
- **The factor changes from place to place.** Take it where the line is (its midpoint for a
  short line). For a long one, transform its ends to a geographic CRS and ask `geodesic` (the
  geodesic is not the straight line of the map).
- **Longitude from another meridian.** `lon` counts from the CRS's prime meridian. In
  EPSG:27572 (NTF (Paris)) 0 is Paris, 2.33722917 degrees east of Greenwich: take that off a
  Greenwich longitude. `lon` and `lat` are degrees although that CRS states grads.
- **The latitude is the geodetic one** (planetographic on another planet), also for a CRS
  whose base counts a planetocentric latitude.
- **Not the map's x and y.** The place is given as longitude and latitude. For a point you have
  in the CRS, transform it back to the CRS's own datum first (a `Transformer` to it,
  `inverse`).
- **The ellipsoid is the CRS's own**, also where the projection's formulas are those of a
  sphere: the equal-area EPSG:3975 has an `areal` of 1.0045 at the equator, not 1.
- **Outside the area of use** the values are right for the projection, and the scale can be far
  from 1.
- **Many places.** Every call takes the CRS apart anew, which takes much longer than a
  transformed point. For a dense grid of places, measure at some and interpolate.
- **`ValueError`**: the CRS is not projected (a compound CRS counts as its horizontal part), a
  number is NaN or infinite, or the latitude is beyond 90 degrees.
- **`ProjTransformError`**: no value at that place. The values are measured twice, from
  places 64 m and 128 m to each side (on the Earth), and given only where the two agree within
  1e-6. So there is none:
  - where the projection has no value, or within 128 m of a place where its map ends or is
    cut: 90 degrees of longitude from the central meridian on the equator in UTM, longitude 180
    in EPSG:3857 (179.99 has a value), the edge of a zone in a grid of zones (EPSG:32600);
  - on the joins of a projection that PROJ computes from a table (Robinson, ESRI:54030: every
    5 degrees of latitude but the equator), and where the scale changes too fast (a Mercator above 89.4
    degrees);
  - nearer to a pole than 0.0029 degrees (320 m on the Earth), in any projection;
  - everywhere in a CRS whose projection method PROJ does not have, such as EPSG:22300.

  The message says which. Ask a little to the side, or use the CRS inside its area of use.
