# Find a CRS and read what it says

A `Crs` is made from one of these texts:

- an authority code (`EPSG:4326`, `OGC:CRS84`) or a compound code (`EPSG:2277+5703`)
- a URN (`urn:ogc:def:crs:EPSG::4326`) or an OGC URL (`http://www.opengis.net/def/crs/EPSG/0/4326`)
- WKT, PROJ JSON, or a PROJ string with `+type=crs`
- a name (`wgs 84/utm zone 14n`) or an alternative name (`WGS_1984_UTM_Zone_14N`).
  Two names can be joined (`NAD83 + NAVD88 height`).

If the text is only part of the name PROJ found (`Pulkovo` in `Pulkovo 1995`, ignoring case and
spaces) and has no exact match, `newCrs` raises `ProjDefinitionError` with up to five candidates
and their codes. When PROJ joins two names, the rule applies to each.

PROJ can still match part of an alternative name (`Ukraine` gives `UCS-2000`). A few names,
such as `Graciosa`, belong to several systems and PROJ picks one. Check `name` and `id`, or
use a code from the [list of CRS](#searching-the-list).

## The example

```nim
import std/options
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
let place = some(Coord(x: -99.5, y: 30.5))
var found: seq[string]
for info in ctx.findCrs("texas central", place, kinds = {ckProjected}):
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

`findCrs` lists the CRS whose name holds all the words you give, in any order and ignoring
case, whose area of use holds a place (longitude `x`, latitude `y` in degrees), or both. Names
equal to the words come first. It lists and never chooses: the list may hold systems that
differ in unit, datum or axes. See [the API reference](../api.md#findcrs).

`crsCatalog` returns the whole list as plain `CrsInfo` values. By default both list the
projected and 2D geographic CRS of EPSG, without deprecated ones, on Earth. Their arguments
choose the kinds, the authority and deprecated entries; `crsCatalog` also chooses the body:
see [the API reference](../api.md#crscatalog). For any other test (area, method), filter that
list with ordinary Nim. In both cases make the CRS with `ctx.newCrs(info.id)`.

Every `findCrs` call reads the whole list. To search at each keystroke, keep the list of
`crsCatalog` and filter that.

An area is a box in degrees. `west > east` means it crosses the antimeridian, which `findCrs`
takes into account and a simple `west <= lon and lon <= east` test does not. The list keeps
PROJ's order by authority. Within an authority, numeric codes come first in numeric order
(`EPSG:9990` before `EPSG:10158`), followed by text codes in text order.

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

- `ProjDefinitionError` means PROJ could not read the text, it describes something other than
  a CRS, or `newCrs` refused a partial name.
- A PROJ string without `+type=crs` is an operation, not a CRS.
- A CRS from a PROJ string, or from WKT without an identifier, has `id` "". No code is
  guessed for it.
- A retired code is not in the list unless `deprecated = true`.

The messages are in [the error table](../limits.md#errors).
