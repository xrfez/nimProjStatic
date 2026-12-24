# Find a CRS and read what it says

A `Crs` is made from an authority code, WKT, PROJ JSON or a PROJ string. When you do not know
the code, search the list of CRS in the embedded database.

## The example

```nim
import std/[options, strutils]
import nimProjStatic

let ctx = newProjContext()

# From a code, from WKT, from a PROJ string.
let utm = ctx.newCrs("EPSG:32614")
let fromWkt = ctx.newCrs(utm.toWkt)
let fromString = ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs")
echo utm
echo fromString, " [", fromString.id, "]"
doAssert fromWkt.id == "EPSG:32614"
doAssert fromString.isEquivalentTo(utm, ignoreAxisOrder = true)

# Projected CRS with "Texas Central" in the name whose area of use holds a point.
let all = ctx.crsCatalog(kinds = {ckProjected}) # build once and keep
let (lon, lat) = (-99.5, 30.5)
var found: seq[string]
for info in all:
  if "Texas Central" in info.name and info.area.isSome:
    let a = info.area.get
    if a.west <= lon and lon <= a.east and a.south <= lat and lat <= a.north:
      found.add info.id
      if info.id == "EPSG:2277":
        echo info.name, " | ", info.projectionMethod
doAssert "EPSG:2277" in found

# What a CRS tells about itself: its axes in its own order, and their units.
for a in ctx.newCrs("EPSG:4326").axes:
  echo a.name, ", ", a.direction, ", ", a.unitName

# The order and unit a transformer uses.
let t = ctx.newTransformer("EPSG:4326", "EPSG:2277")
for a in t.sourceAxes:
  echo "x/y source: ", a.direction, ", ", a.unitName
for a in t.targetAxes:
  echo "x/y target: ", a.direction, ", ", a.unitName
```

## What comes out

```text
WGS 84 / UTM zone 14N (EPSG:32614)
unknown []
NAD83 / Texas Central (ftUS) | Lambert Conic Conformal (2SP)
Geodetic latitude, north, degree
Geodetic longitude, east, degree
x/y source: east, degree
x/y source: north, degree
x/y target: east, US survey foot
x/y target: north, US survey foot
```

## Searching the list

`crsCatalog` returns plain `CrsInfo` values. By default it lists the projected and 2D
geographic CRS of EPSG on Earth, without deprecated ones. Its arguments choose the kinds, the
authority and the body: see [the API reference](../api.md#crscatalog). Filter by name, kind,
area or method with ordinary Nim, then call `ctx.newCrs(info.id)`.

An area is a box in degrees. `west > east` means it crosses the antimeridian, so the simple
test above does not fit such a box. The list keeps PROJ's order by authority. Within an
authority, numeric codes come first in numeric order (`EPSG:9990` before `EPSG:10158`),
followed by text codes in text order.

## What a `Crs` tells

| Ask | Answer |
|---|---|
| `name`, `id` | its name, and "AUTHORITY:CODE" or "" |
| `axes` | name, abbreviation, direction and unit of each axis, in the CRS's order |
| `toWkt` | the CRS as WKT2 or WKT1 |
| `==`, `isEquivalentTo` | the same in every property, or the same for transforming |

A `Crs` has no area of use to ask for. It is in the `CrsInfo` of the list.

## Axis order and units

In `transform`, x is east and y north (z up), in degrees or in the CRS's linear unit. This
holds even where the CRS itself is northing first, such as EPSG:4326, EPSG:2180 and EPSG:3035.
`axes` shows the CRS's own order; `sourceAxes` and `targetAxes` show the order used.

A CRS for which east and north would be false, such as EPSG:2065 (south, west) or EPSG:4807
(grads), is refused with `ProjAxisError`. With `allowOtherAxes = true` it is accepted, and the
coordinates are what `sourceAxes` and `targetAxes` say. Geocentric CRS are X, Y, Z in metres.

## What can go wrong

- PROJ cannot read the text, or it is not a CRS: `ProjDefinitionError`.
- A PROJ string without `+type=crs` is an operation, not a CRS.
- A CRS from a PROJ string, or from WKT without an identifier, has `id` "". No code is
  guessed for it.
- A retired code is not in the list unless `deprecated = true`.

The messages are in [the error table](../limits.md#errors).
