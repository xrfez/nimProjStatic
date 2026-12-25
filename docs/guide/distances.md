# Distance on the map to distance on the ground

The distance between two points of a projected CRS is a distance on its map. On the ground it
is a little longer or shorter: `scaleFactors` says by how much, at a place. It also says how far
grid north (+y) is turned from true north.

## The example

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

## What the numbers are

| Field | Meaning |
|---|---|
| `meridional` | map distance over ellipsoid distance, north-south; 1.0 = true |
| `parallel` | the same, east-west |
| `areal` | map area over ellipsoid area |
| `convergence` | degrees, grid north from true north, positive when grid north is east of it |

`meridional` and `parallel` are equal in a conformal projection (transverse Mercator, UTM,
Lambert conformal). In others (an equal-area one such as EPSG:3035) they differ, and the scale
of a line depends on its direction: these two numbers alone do not give it.

## What can go wrong

- **The height is not in it.** A factor is between the map and the ellipsoid. A distance
  measured on ground high above the ellipsoid is longer than the ellipsoid distance, by about
  1 part in 6400 per kilometre of height; correct for that yourself.
- **The factor changes from place to place.** Take it where the line is (its midpoint for a
  short line). This package has no distance on the ellipsoid for long lines.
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
    5 degrees of latitude), and where the scale changes too fast (a Mercator above 89.4
    degrees);
  - nearer to a pole than 0.0029 degrees (320 m on the Earth), in any projection;
  - everywhere in a CRS whose projection method PROJ does not have, such as EPSG:22300.

  The message says which. Ask a little to the side, or use the CRS inside its area of use.
