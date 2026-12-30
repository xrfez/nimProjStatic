# nimProjStatic API

PROJ coordinate transformations for Nim, with PROJ and its EPSG database
compiled in: a program using this package needs no PROJ installation and
never reads a `proj.db` from the disk.

* `context`: `ProjContext`, one per thread; grid directories.
* `crs`: `Crs` from "EPSG:nnnn", WKT or a PROJ string.
* `catalog`: the CRS in the database (`crsCatalog`), and `findCrs`, by name or place.
* `identify`: `getEpsgMatches`, EPSG codes suggested for a CRS without one.
* `transform`: `Transformer`: points and arrays, forward and inverse, x
  east and y north (a CRS for which that would be false is refused unless
  asked for); per call, how the points were transformed (`Outcome`); and
  the better operations a missing grid keeps out, or one PROJ cannot compute
  (no grid helps, also when one is listed), where they would apply.
* `factors`: `scaleFactors`, the scale and convergence of a projected CRS
  at a place.
* `geodesic`: `geodesic`, `geodesicPoint` and `geodesicArea`: distance,
  direction, and the area and perimeter of a ring, on the ellipsoid.
* `errors`: `ProjError` and its subtypes.

See the [README](../README.md) for examples. Regenerate this page with `nim apidoc`.

## nimProjStatic/catalog

The coordinate reference systems in PROJ's database: all of them
(`crsCatalog`, for a picker or a filter box) or those that match words or a
place (`findCrs`). `newCrs` then makes the one the user chose, from its
`CrsInfo.id`.

### `CrsKind`

```nim fragment
CrsKind = enum
  ckGeographic2D,           ## longitude and latitude, such as EPSG:4326
  ckGeographic3D,           ## with an ellipsoidal height
  ckGeocentric,             ## Earth-centred X, Y, Z
  ckProjected,              ## a map projection, such as a UTM zone
  ckVertical,               ## heights or depths
  ckCompound,               ## a horizontal CRS with a vertical one
  ckOther ## any other kind: PROJ's list does not tell engineering and
          ## derived projected systems apart
```

The kinds of CRS PROJ's database list tells apart.

### `CrsInfo`

```nim fragment
CrsInfo = object
  authority*: string         ## such as "EPSG"
  code*: string              ## such as "4326"
  name*: string              ## such as "WGS 84 / UTM zone 14N"
  kind*: CrsKind
  deprecated*: bool
  areaName*: string          ## the area of use in words; "" when none
  area*: Option[LonLatBox]   ## the area of use; none when the database has none
  projectionMethod*: string  ## such as "Transverse Mercator"; "" for a CRS
                             ## that is not projected, and for some that are
```

One database entry: plain data, valid after the context is gone.

### `id`

```nim fragment
func id(i: CrsInfo): string
```

"AUTHORITY:CODE", such as "EPSG:4326": the text `newCrs` takes.

Raises nothing.

### `crsCatalog`

```nim fragment
proc crsCatalog(ctx: ProjContext; kinds = {ckProjected, ckGeographic2D};
                authority = "EPSG"; deprecated = false; body = "Earth"): seq[
    CrsInfo]
```

The CRS of `kinds` that the embedded database holds for `authority`
("" for every authority) on the celestial `body` ("" for every body: the
IAU_2015 authority lists the systems of other planets). The list keeps
PROJ's order by authority. Within each authority, codes stored as numbers
come first in numeric order, followed by codes stored as text in text
order. An empty `kinds` lists every kind.
Deprecated entries are left out unless `deprecated` is true (they are
then listed with the rest, marked in `CrsInfo.deprecated`).

The list is plain data, safe to keep and to sort or filter by name; make
the CRS itself with `ctx.newCrs(info.id)`. Kinds are filtered here, after
PROJ's list is read, which takes about 90 ms (release build, EPSG v13.108)
whatever `kinds` is; build the list once and keep it. Raises
`ProjError` when PROJ cannot read its database, and `ProjThreadError` on
another thread than the context's.

Raises `ProjThreadError`, `ProjError`.

### `findCrs`

```nim fragment
proc findCrs(ctx: ProjContext; words = ""; place = none(Coord);
             kinds = {ckProjected, ckGeographic2D}; authority = "EPSG";
             deprecated = false): seq[CrsInfo]
```

The CRS whose name holds all the blank-separated `words`, in any order,
ignoring case, and whose area of use holds `place`. Leave out either one,
but not both. A word may be any part of a name ("14n", "tex").

`place` is longitude `x` and latitude `y` in degrees; its `z` and `t` are
not read. The edges of an area count as inside, an area may cross the
antimeridian, and a longitude outside -180..180 is the same place as the
one inside it. With a `place`, a CRS without a stated area is not listed.

Names equal to `words` (ignoring case and blanks at the ends or in runs)
come first; otherwise the order is
that of `crsCatalog`, which also says what `kinds`, `authority` and
`deprecated` choose. Nothing found gives an empty list. Only systems of
Earth are searched: `authority = "IAU_2015"` gives the few of its systems
that the database counts as Earth's (36 of 2189 by default). For other
bodies use `crsCatalog(body = ...)`.

It lists and never chooses: the list may hold systems that differ in
unit, datum or axes. Make the one chosen with `ctx.newCrs(info.id)`.

Every call reads the whole list: a call takes about 90 ms (release build,
EPSG v13.108). To search at each keystroke, keep the list of `crsCatalog`
and filter that.

Raises `ValueError` when `words` is blank and there is no `place`, or when
the place's longitude or latitude is NaN or infinite or its latitude is
beyond 90; `ProjError` when PROJ cannot read its database, and
`ProjThreadError` on another thread than the context's.

Raises `ValueError`, `ProjThreadError`, `ProjError`.

## nimProjStatic/context

PROJ contexts: where the database and grid files come from.

A context reads the EPSG database compiled into this package, never a
`proj.db` on the disk or a database named by `PROJ_AUX_DB`, and opens only
the grid files below the directories given to it (and PROJ's own small
files compiled into the library): never the working directory,
`PROJ_DATA`, PROJ's user directory, a PROJ installation or a path a PROJ
string names elsewhere. Network access is not compiled in, so a missing
grid is never fetched: it is reported (see `transform.betterAnywhere`).

### `ProjContext`

```nim fragment
ProjContext = object
```

A PROJ context: the database connection, the grid directories and the
error state that every CRS and transformer made with it uses.

One context per thread: a context, and every `Crs` and `Transformer`
made with it, must only be used by the thread that made it (PROJ's
objects belong to their context, which is not thread-safe, and the
references between them are not atomic). Every call checks this and
raises `ProjThreadError` on another thread. A thread makes its own
context with `newProjContext`.

A `ProjContext` cannot be copied (move it, or pass it as a parameter).
The CRS and transformers made with it keep the underlying PROJ context
alive, so they stay valid after the `ProjContext` itself is gone.

### `newProjContext`

```nim fragment
proc newProjContext(gridDirs: openArray[string] = []): ProjContext
```

A new context, searching `gridDirs` for grid files, in that order.
Make one per thread: using it, or what is made with it, on another
raises `ProjThreadError`. Raises `ValueError` for a directory that does
not exist, `ProjError` if PROJ cannot set up the context, and `OSError`
when the current directory cannot be read.

With `-d:nimProjStaticExternalSqlite` (the program supplies SQLite), it
first checks that this SQLite suits PROJ (thread-safe, 3.11 or newer) and
raises `ProjError` with the reason before PROJ opens its database. The
check is two calls into SQLite, made on every call; with the bundled
SQLite it is compiled out.

Raises `ProjError`, `ValueError`, `OSError`.

### `addGridDirectory`

```nim fragment
proc addGridDirectory(ctx: var ProjContext; dir: string)
```

Adds `dir` to the directories searched for grid files, after those
already there. Transformers made afterwards can use its grids. A
`Transformer` made before keeps its operations, and its reports
(`candidates`, `betterAt`) do not count the grids of `dir`, but at transform
time it may still read one of them: make a new transformer after adding a
folder. Raises `ValueError` if `dir` does not exist, and `OSError` when the
current directory cannot be read.

Raises `ValueError`, `ProjError`, `ProjThreadError`, `OSError`.

### `gridDirectories`

```nim fragment
proc gridDirectories(ctx: ProjContext): seq[string]
```

The directories searched for grid files, in search order: as given, a
relative one made absolute. A separator at the end is kept here; the paths
of grid files (`GridUse.path`) have one separator after the directory.

Raises `ProjThreadError`.

### `projVersion`

```nim fragment
proc projVersion(): string
```

The PROJ release compiled into this package, such as "9.9.1".

Raises nothing.

### `databaseMetadata`

```nim fragment
proc databaseMetadata(ctx: ProjContext; key: string): string
```

A value from the embedded database's metadata table, or "" when it has
no `key`. Keys include "EPSG.VERSION" (the EPSG dataset's version, such as
"v13.108"), "EPSG.DATE" and "PROJ.VERSION".

Raises `ProjThreadError`.

## nimProjStatic/crs

Coordinate reference systems.

A `Crs` is made from an authority code ("EPSG:4326"), WKT (1 or 2), PROJ
JSON, a PROJ string with `+type=crs` or a name ("WGS 84"), read with
the context's embedded database.

### `Crs`

```nim fragment
Crs = object
```

A coordinate reference system. Copies share one immutable PROJ object.
A default `Crs` holds none (`isNil`); use one made by `newCrs`.

### `CrsKind`

```nim fragment
CrsKind = enum
  ckGeographic2D,           ## longitude and latitude, such as EPSG:4326
  ckGeographic3D,           ## with an ellipsoidal height
  ckGeocentric,             ## Earth-centred X, Y, Z
  ckProjected,              ## a map projection, such as a UTM zone
  ckVertical,               ## heights or depths
  ckCompound,               ## a horizontal CRS with a vertical one
  ckOther ## any other kind: PROJ's list does not tell engineering and
          ## derived projected systems apart
```

The kinds of CRS PROJ's database list tells apart.

### `isNil`

```nim fragment
proc isNil(ctx: ProjContext): bool
```

True for a default or moved-from `ProjContext`, which holds no context.
Using one raises `AssertionDefect`. Checks the thread otherwise.

Raises `ProjThreadError`.

### `isNil`

```nim fragment
proc isNil(c: Crs): bool
```

True for a default or moved-from `Crs`, which holds no CRS; the `errors`
module says what using one does. Checks the thread otherwise.

Raises `ProjThreadError`.

### `LonLatBox`

```nim fragment
LonLatBox = object
  west*, south*, east*, north*: float
```

An area in degrees of longitude and latitude. `west > east` crosses the
antimeridian.

### `WktVersion`

```nim fragment
WktVersion = enum
  wkt2019,                  ## WKT2:2019 (ISO 19162:2019)
  wkt2015,                  ## WKT2:2015 (ISO 19162:2015)
  wkt1Gdal,                 ## WKT1 as GDAL writes it
  wkt1Esri                   ## WKT1 as ESRI writes it
```

The WKT dialects `toWkt` writes.

### `Ellipsoid`

```nim fragment
Ellipsoid = object
  name*: string              ## such as "WGS 84" or "Clarke 1880 (IGN)"
  semiMajor*: float          ## the equatorial radius in metres
  inverseFlattening*: float  ## 1/f; 0 for a sphere
```

The ellipsoid a CRS's latitudes and heights refer to.

### `Axis`

```nim fragment
Axis = object
  name*: string              ## such as "Easting" or "Geodetic latitude"
  abbreviation*: string      ## such as "E" or "Lat"
  direction*: string         ## PROJ's word: "east", "north", "up", "south",
                             ## "west", "geocentricX", ...
  unitName*: string          ## such as "metre", "US survey foot", "degree", "grad"
  unitFactor*: float         ## the unit in metres (linear) or radians (angular)
  angular*: bool             ## an angle: a geographic CRS's longitude or latitude
```

One axis of a CRS's coordinate system.

### `newCrs`

```nim fragment
proc newCrs(ctx: ProjContext; definition: string): Crs
```

Reads an authority code ("EPSG:4326", "OGC:CRS84"), a compound code
("EPSG:2277+5703"), a URN ("urn:ogc:def:crs:EPSG::4326"), an OGC URL,
WKT, PROJ JSON, a PROJ string with `+type=crs`, a name or an alternative
name. "A + B" joins two names.

Raises `ProjDefinitionError` if PROJ cannot read the text or it describes
something other than a CRS. For rejected text containing only digits
after trimming whitespace, `write "EPSG:N"` follows PROJ's reason.
If the text is only part of the name found (ignoring case and spaces)
and has no exact match, the same error lists up to five candidates with
codes. Check `name` and `id` or use a code.

Raises `ProjThreadError`, `ProjDefinitionError`.

### `axes`

```nim fragment
proc axes(c: Crs): seq[Axis]
```

The axes of `c` in the order the CRS defines them: a compound CRS's
horizontal axes then its vertical one. EPSG:4326 gives north, east (in
degrees); a `Transformer` uses its own order (`sourceAxes`).

Raises `ProjThreadError`.

### `name`

```nim fragment
proc name(c: Crs): string
```

The CRS's name, such as "WGS 84" or "NAD83 / Texas Central (ftUS)".

Raises `ProjThreadError`.

### `id`

```nim fragment
proc id(c: Crs): string
```

The CRS's first identifier as "AUTHORITY:CODE", such as "EPSG:4326", or
"" when it has none (a CRS read from a PROJ string or from WKT without
an ID).

Raises `ProjThreadError`.

### `toWkt`

```nim fragment
proc toWkt(c: Crs; version = wkt2019; multiline = true): string
```

The CRS as WKT of `version`, indented on several lines or on one. Raises
`ProjError` when the CRS cannot be written in that dialect (WKT1 cannot
hold every CRS that WKT2 can).

Raises `ProjThreadError`, `ProjError`.

### `kind`

```nim fragment
proc kind(c: Crs): CrsKind
```

What sort of CRS `c` is. A derived geographic CRS counts as geographic;
engineering, derived projected and temporal ones are `ckOther`.

`kind`, `area`, `areaName`, `unitName`, `deprecated` and `ellipsoid` of a
bound CRS (one with a datum shift, such as `+towgs84`) are those of its
base CRS, as `axes` gives them; `toWkt`, `toProjJson` and `toProjString`
write the bound CRS, shift included.

Raises `ProjThreadError`.

### `area`

```nim fragment
proc area(c: Crs): Option[LonLatBox]
```

The area of use of `c`; none when it states none (a CRS from a PROJ
string, or WKT without one). A compound CRS that states none itself gives
its horizontal part's. Of a CRS that states several areas (EPSG:3021 has
two), this is the first, which may not be the one in its `CrsInfo`; a
`Transformer` judges points by all of them.

Raises `ProjThreadError`.

### `areaName`

```nim fragment
proc areaName(c: Crs): string
```

The area of use in words, such as "World."; "" when none. It belongs to
the same area as `area`. For EPSG:4326, `CrsInfo.areaName` lists the
countries instead.

Raises `ProjThreadError`.

### `unitName`

```nim fragment
proc unitName(c: Crs): string
```

The unit of the first axis in `axes`, such as "US survey foot", "metre" or
"degree"; "" when the CRS has no axis.

Raises `ProjThreadError`.

### `deprecated`

```nim fragment
proc deprecated(c: Crs): bool
```

True when the database has retired the code `c` carries (its `id`), whatever
`c` was read from. For a CRS without a code, or with one the database does
not hold, false says nothing: "EPSG:2008+5703" has no code of its own and is
false, though EPSG:2008 is retired. Such a CRS is true only when read from
WKT whose name ends in "(deprecated)".

Raises `ProjThreadError`.

### `ellipsoid`

```nim fragment
proc ellipsoid(c: Crs): Ellipsoid
```

The ellipsoid of `c`: that of its geodetic CRS (a projected CRS's base, a
compound CRS's horizontal part). Raises `ProjError` when it has none (a
vertical or an engineering CRS).

Raises `ProjThreadError`, `ProjError`.

### `toProjString`

```nim fragment
proc toProjString(c: Crs): string
```

The CRS as a PROJ string with `+type=crs`. Raises `ProjError` when PROJ
cannot write one (an engineering CRS, or a map projection PROJ strings
have no form for).

A PROJ string loses much: the CRS's name and code, the datum's name and
often the datum itself (only the ellipsoid is left), the area of use, and a
vertical datum without a geoid grid. `newCrs` reads what is lost as PROJ's
default, and does not say so:
- the order of the axes, and sometimes their direction: north, east becomes
  east, north, and so does south, west in EPSG:8044, while EPSG:2065 keeps
  its own (the string says `+axis=`);
- the angular unit: a geographic CRS in grads (EPSG:4807) becomes one in
  degrees;
- the ellipsoidal height: a 3D geographic CRS (EPSG:4979) becomes 2D;
- the sense of a depth: it becomes a height (EPSG:9289).

So the CRS read back need not be `isEquivalentTo` this one, even with
`ignoreAxisOrder` (which does not cover a projected CRS's own axis order).
A vertical CRS's string may be one that `newCrs` refuses. Use it for
programs that take nothing else; to keep or hand on a CRS use `toWkt` or
`toProjJson`.

Raises `ProjThreadError`, `ProjError`.

### `toProjJson`

```nim fragment
proc toProjJson(c: Crs; multiline = true): string
```

The CRS as PROJ JSON, indented on several lines or on one; `newCrs` reads
it back. Raises `ProjError` when PROJ cannot write it.

Raises `ProjThreadError`, `ProjError`.

### `==`

```nim fragment
proc `==`(a, b: Crs): bool
```

True when `a` and `b` are the same CRS in every property, names and
identifiers included. Two empty `Crs` are equal.

Raises `ProjThreadError`.

### `isEquivalentTo`

```nim fragment
proc isEquivalentTo(a, b: Crs; ignoreAxisOrder = false): bool
```

True when `a` and `b` describe the same CRS for transforming coordinates,
whatever their names, identifiers and units of the same size. With
`ignoreAxisOrder`, a geographic CRS (or a projected CRS's base) in
latitude, longitude order also equals one in longitude, latitude order.

Raises `ProjThreadError`.

### `$`

```nim fragment
proc `$`(c: Crs): string
```

The name and identifier, such as "WGS 84 (EPSG:4326)"; "(empty Crs)" for
a default `Crs`.

Raises `ProjThreadError`.

## nimProjStatic/errors

The exceptions this package raises for what PROJ reports.

Every one is a `ProjError`, which carries PROJ's message and its error
number. Catch `ProjError` to handle them all, or a subtype to handle one
kind of failure. Arguments this package itself refuses (arrays of different
lengths, objects of two contexts, a grid directory that does not exist)
raise `ValueError`. Nothing here raises a `Defect` for bad input. Using a
default or moved-from `ProjContext`, `Crs` or `Transformer` (see `isNil`)
is a programming error and raises `AssertionDefect`, with `-d:danger`
too. An empty (default or moved-from) `Crs` has exceptions: `newTransformer`
raises `ValueError` for it, as source or target; `$` gives "(empty Crs)";
`==` and `isEquivalentTo` accept it.
`ProjThreadError` is raised by any call that uses an object on another
thread than the one that made its context.

### `ProjError`

```nim fragment
ProjError = object of CatchableError
  code*: int ## PROJ's error number (`proj_context_errno`, `proj_errno`),
             ## 0 when PROJ gave none. 1024-2047: a definition or operation
             ## that cannot be set up; 2048-4095: a coordinate that cannot
             ## be transformed; 4096 and above: other errors.
```

A failure PROJ reported. `msg` holds PROJ's own message, with what was
asked for.

### `ProjDefinitionError`

```nim fragment
ProjDefinitionError = object of ProjError
```

PROJ could not read the text, it describes something other than a CRS,
or it matches only part of the CRS name and has no exact match.

### `ProjOperationError`

```nim fragment
ProjOperationError = object of ProjError
```

No coordinate operation could be set up between two CRS (or none that
meets the options asked for, such as `onlyBest`).

### `ProjTransformError`

```nim fragment
ProjTransformError = object of ProjError
```

A coordinate that could not be transformed: outside the area of the
projection or of a grid, not a number, or with no operation for it.

### `ProjThreadError`

```nim fragment
ProjThreadError = object of ProjError
```

A context, CRS or transformer used on another thread than the one that
made the context. Each thread needs its own (`newProjContext`).

### `ProjAxisError`

```nim fragment
ProjAxisError = object of ProjError
```

A transformer refused because a CRS's coordinates, put in this
package's order, would not be east, north (and up) in degrees or the
CRS's own linear unit: a south- or west-oriented projected CRS, one that
states east, north but has a negative scale factor, or a geographic CRS
in grads. See `newTransformer`'s `allowOtherAxes`.

## nimProjStatic/factors

Distance on the map to distance on the ground: the scale and the meridian
convergence of a projected CRS at a place.

### `ScaleFactors`

```nim fragment
ScaleFactors = object
  meridional*: float         ## scale along the meridian, 1.0 = true scale
  parallel*: float           ## scale along the parallel, 1.0 = true scale
  areal*: float              ## scale of areas, 1.0 = true scale
  convergence*: float ## degrees, grid north from true north, positive when grid north is east of
                      ## (clockwise from) true north
```

A projected CRS's map at one place.

### `scaleFactors`

```nim fragment
proc scaleFactors(c: Crs; lon, lat: float): ScaleFactors
```

The scale and the meridian convergence of the projected CRS `c` at a
place (a compound CRS: of its horizontal part).

`lon` and `lat` are degrees on the CRS's own datum, east and north
positive, longitude first whatever the CRS's axis order. `lat` is the
geodetic (planetographic) latitude, also for a CRS of another planet
whose base counts a planetocentric one. The longitude counts from the
CRS's own prime meridian, which is not always Greenwich: in EPSG:27572
(and every CRS on NTF (Paris)) 0 is the meridian of Paris, 2.33722917
degrees east of Greenwich, and although the CRS states that meridian in
grads, `lon` and `lat` here are degrees.

A scale factor is map distance over distance on the ellipsoid; height is
not in it. The CRS's unit is not in it either: in a CRS in US survey
feet (EPSG:2277) a factor is near 1, both distances in one unit. For a
conformal projection (UTM, Lambert conformal) `meridional` and
`parallel` are equal.

The convergence is the direction of grid north (+y of a map with x east
and y north) clockwise from true north, so that true azimuth = grid
azimuth + convergence: in UTM north of the equator it is positive east of
the central meridian (+1.0 degree at 97 W, 30 N in EPSG:32614, central
meridian 99 W) and negative west of it. A south- or west-oriented CRS is
measured as the same projection with x east and y north.

The distance on the ellipsoid is always on the CRS's own, also where the
projection's formulas are those of a sphere: the equal-area EPSG:3975 has
an `areal` of 1.0045 at the equator, for that sphere is not the ellipsoid.

Outside the CRS's area of use the values are right but the scale can be
far from 1.

The values are measured twice, from places 64 m to each side and from
places 128 m to each side (on the Earth), and given only where the two
agree within 1e-6. So there is no value, but a `ProjTransformError`,
within 128 m of a place where the map ends, is cut or is not smooth: 180
degrees from the central meridian of a Mercator (EPSG:3857 at longitude
180; 179.99 has a value), 90 degrees from it on the equator in a
transverse Mercator, on the edge of a zone in a grid of zones
(EPSG:32600), on the joins of a projection that PROJ computes from a table
(Robinson, ESRI:54030: every 5 degrees of latitude but the equator), and
where the scale changes too fast (a Mercator above 89.4 degrees). Nor is
there a value nearer to a pole than 0.0029 degrees (320 m on the Earth),
in any projection.

Every call takes the CRS apart anew, which takes much longer than a
transformed point: for a dense grid of places, measure at some and
interpolate.

Raises `ValueError` when `c` is not a projected CRS (a derived projected
CRS, such as a site grid laid over a UTM zone, is not measured), when
`lon` or `lat` is NaN or infinite, and when `lat` is beyond 90 or -90;
`ProjTransformError` where the projection has no value (a longitude
beyond 10 radians, 573 degrees, is one), where the two measurements
differ, near a pole, and everywhere in a CRS whose projection method PROJ
does not have (EPSG:22300).

Raises `ProjThreadError`, `ValueError`, `ProjError`, `ProjTransformError`.

## nimProjStatic/geodesic

Distance, direction and area on the ellipsoid of a geographic CRS.

### `Geodesic`

```nim fragment
Geodesic = object
  distance*: float           ## metres on the ellipsoid
  azimuth1*: float ## degrees clockwise from true north at the first point, the direction of
                   ## travel there, from -180 to 180
  azimuth2*: float ## the same at the second point, still the direction of travel: the way
                   ## back from it is `azimuth2 + 180`
```

The geodesic from a first point to a second.

### `GeodesicArea`

```nim fragment
GeodesicArea = object
  area*: float               ## square metres on the ellipsoid
  perimeter*: float          ## metres on the ellipsoid
```

The geodesic area and perimeter of a ring.

### `geodesic`

```nim fragment
proc geodesic(c: Crs; a, b: Coord): Geodesic
```

The distance from `a` to `b` on the ellipsoid of the geographic CRS `c`
(a compound CRS: of its horizontal part), and the direction of the
geodesic at both ends.

`x` is the longitude and `y` the latitude, in degrees, on the CRS's own
datum and from its own prime meridian, longitude first whatever the CRS's
axis order (also where the CRS states grads). `x` is east positive and `y`
north positive, also where the CRS counts longitude west: then `x` runs
east, the opposite way to the value the CRS states. `z` and `t` are not
read. Any finite longitude is taken, and the line may cross the antimeridian.

The distance is on the ellipsoid, not at the height of the points, and it
is not the distance on a map (`scaleFactors` relates the two).

From a point to itself the distance is 0 apart from rounding (a joined
multiplication and addition can leave less than 1e-9 m), and both azimuths are
180, or 0 south of the equator (at a pole given with two longitudes, other
values): none says anything about a direction. Between opposite points (and
nearly opposite ones on the equator) there are several shortest lines: the
distance is right, and the azimuths are those of one of them. At a pole an
azimuth counts from the meridian of the longitude given there.

Raises `ValueError` when `c` is not a geographic CRS: a projected,
geocentric, vertical, planetocentric or derived CRS. A derived CRS such
as a rotated pole may count angles on a turned ellipsoid. Also raises
when a longitude or latitude is NaN or infinite, or latitude is outside
-90 to 90.

After transforming from a planetocentric CRS to a geographic CRS with
geodetic latitude, put the output in longitude, latitude order, in degrees
with east and north positive. For example, a transformer made with
`allowOtherAxes` can give latitude first and longitude positive west.

Raises `ProjThreadError`, `ValueError`, `ProjError`.

### `geodesicPoint`

```nim fragment
proc geodesicPoint(c: Crs; a: Coord; azimuth, distance: float): Coord
```

The point `distance` metres from `a` along the geodesic that leaves `a` at
`azimuth`, degrees clockwise from true north, on the ellipsoid of the
geographic CRS `c` (a compound CRS: of its horizontal part).

`a` and the result are longitude `x` and latitude `y` in degrees, as in
`geodesic`. The result's longitude is from -180 to 180, and its `z` and
`t` are those of `a`. A negative distance goes the opposite way. A
distance longer than the way around goes around; its rounding is about
1e-16 of it. At a pole the azimuth counts from the meridian of `a.x`.

Raises `ValueError` when `c` is not a geographic CRS, as `geodesic`; when
a number is NaN or infinite; and when `a.y` is beyond 90 or -90.

Raises `ProjThreadError`, `ValueError`, `ProjError`.

### `geodesicArea`

```nim fragment
proc geodesicArea(c: Crs; lon, lat: openArray[float]): GeodesicArea
```

Measures a ring on the ellipsoid of the geographic CRS `c` (a compound
CRS uses its horizontal part). Edges follow the shortest geodesics.
Give longitude east and latitude north in degrees, as in `geodesic`.
The ring closes automatically. A repeated closing vertex is optional; it
has the same numbers as the first vertex (0 and 360 are two vertices).

Area is nonnegative in either direction so the same boundary gives the
same measurement. For a simple ring the smaller region is measured,
including a polar cap if it is the smaller region. If the intended
region covers more than half the ellipsoid, the area is its complement.
Loops of a self-intersecting ring contribute with their winding signs
before the absolute value is taken.

Raises `ValueError` for different array lengths, fewer than three
vertices excluding the optional closing vertex, or an invalid CRS or
coordinate as in `geodesic`.

Raises `ProjThreadError`, `ValueError`, `ProjError`.

## nimProjStatic/identify

Suggestions of EPSG codes for a CRS that carries none.

### `Crs`

```nim fragment
Crs = object
```

A coordinate reference system. Copies share one immutable PROJ object.
A default `Crs` holds none (`isNil`); use one made by `newCrs`.

### `EpsgMatch`

```nim fragment
EpsgMatch = object
  id*: string                ## such as "EPSG:2277"
  name*: string              ## the EPSG CRS's name
  confidence*: int           ## PROJ's, 0..100
```

One EPSG CRS that resembles the CRS asked about.

### `getEpsgMatches`

```nim fragment
proc getEpsgMatches(c: Crs): seq[EpsgMatch]
```

The EPSG CRS that PROJ's search (`proj_identify`) finds for `c`, the most
confident first and equals in PROJ's order; empty when it finds none.
Raises `ProjError` when the search itself fails.

This only suggests: `c` is not changed, its `id` stays as it was and
nothing is chosen. A projected, geographic, vertical or compound CRS made
from an EPSG code gives that code.

PROJ's confidence levels, in its own words:
* 100: the name matches the EPSG CRS's name and both are equivalent. For
  a geographic or projected CRS whose axis order the text leaves open (ESRI
  WKT), the axis order is ignored.
* 90: the CRS are equivalent, but the names are not exactly the same.
* 70: the CRS are equivalent, but the names are not.
* 25: the CRS are not equivalent, but the names are somewhat alike.

PROJ gives other values too, such as 60 and 50. Whatever the level, a
match can differ from `c` in units, axis order, datum or names, so check
it: `isEquivalentTo` with `ignoreAxisOrder` tells whether it means the
same. That flag covers latitude and longitude only, so false also comes
when nothing but the order of a projected CRS's axes differs: EPSG lists
north first for EPSG:3035, 31467, 2180 and 2193, ESRI WKT east first. Then
compare `axes`: at 100 or 90, the same directions and units in another
order are no reason to drop the match, and a `Transformer` gives the same
x, y for both. For example:
* UTM zone 14N of NAD83 in US survey feet gives EPSG:26914, which is in
  metres, at 50.
* A PROJ string with an ellipsoid and no datum can give many CRS at one
  level, on different datums.
* A CRS with a shift to another datum (a bound CRS) gives the code of the
  CRS without that shift, and `isEquivalentTo` is false for it: the code
  does not carry the shift. With `+towgs84` or WKT1's `TOWGS84` the level is
  up to 100 when EPSG knows that shift, else at most 70. PROJ refuses to
  search with a grid shift (`+nadgrids`): the search and its levels are then
  those of the CRS without the shift. A compound CRS that PROJ refuses for a
  part with such a shift is searched without any of its shifts too. Otherwise a
  height with a geoid grid (`+geoidgrids`) is searched with it: alone it
  gives an empty list, a compound with it gives EPSG's compound CRS at 25
  at most.
* A compound CRS is matched with EPSG's compound CRS only. When EPSG has
  none for the pair (WGS 84 / UTM zone 14N with NAVD88 height), the result
  is empty although each part has a code. A match can have another height
  unit: EPSG:2277+5703 (heights in metres) gives EPSG:8781 (in feet) at 25.

A deprecated EPSG CRS can be among the matches.

Raises `ProjThreadError`, `ProjError`.

## nimProjStatic/transform

Transforming coordinates between two CRS, and saying how well.

**Axis order and units.** Every coordinate here is x, y, z in the order
PROJ's "normalized for visualization" form of the CRS gives: longitude or
easting first, latitude or northing second, whatever order the CRS itself
defines (EPSG:4326 is latitude first; here it is longitude first). A
geographic CRS is in degrees, a projected one in its own linear unit
(metre, US survey foot, ...), z in the CRS's vertical unit (metres when it
has none) and a geocentric CRS is X, Y, Z in metres. A CRS whose
normalized axes are not east, north (and up), or whose angles are not in
degrees (south-oriented Krovak EPSG:2065, grads EPSG:4807), is refused
with `ProjAxisError` unless `newTransformer` is given `allowOtherAxes`;
`sourceAxes` and `targetAxes` then say what the coordinates are. So is a
projected CRS with a negative scale factor. In ESRI:102470 to ESRI:102489
(the Cape_Lo and Hartebeesthoek94_Lo systems) the axes say east, north, and
`sourceAxes` and `targetAxes` repeat it, but x runs west and y south.

**Accuracy is never silent.** PROJ picks, for each point, an operation it
can run, and falls back without a word when the best one needs a grid
file that is missing (NAD27 to NAD83 in Texas without `us_noaa_conus.tif`
moves points by about 2 m against the grid's result), when the point lies
outside the area of use of every operation (it then uses a ballpark
operation, or the first operation that needs no grid, anywhere), or when
the operation depends on time and no epoch is given (it then runs at the
operation's reference epoch). Here:

* every transform returns (arrays) or records (`lastOutcome`, points and rectangles) an
  `Outcome`: how many points failed, how many went through a ballpark
  operation, outside the operation's or either CRS's area of use, through a
  time-dependent one without an epoch, kept their height untransformed,
  or used an operation of unknown accuracy, and the worst stated accuracy
  used; the array forms can also give the operation used for each point;
* `candidates` lists the operations PROJ chooses from, and `betterForLast`,
  `betterIn`, `betterAt` and `betterAnywhere` the ones it cannot run, for a
  missing grid or a method it cannot compute, that would be strictly more
  accurate at a place. An empty `definition` means PROJ cannot compute the
  method; then no grid helps, also when one is listed; only another pair of
  systems does.

### `LonLatBox`

```nim fragment
LonLatBox = object
  west*, south*, east*, north*: float
```

An area in degrees of longitude and latitude. `west > east` crosses the
antimeridian.

### `NoEpoch`

```nim fragment
NoEpoch = Inf
```

The `t` of a `Coord`, or the `epoch` of an array transform, when no
epoch is given (PROJ's convention).

### `Coord`

```nim fragment
Coord = object
  x*, y*, z*: float
  t*: float = Inf
```

A position: x is longitude or easting, y latitude or northing, z the
height (0 when not used), t the epoch as a decimal year (such as
2024.5) for an operation that depends on time; `NoEpoch` (the
default) when not given.

### `Bounds`

```nim fragment
Bounds = object
  minX*, minY*, maxX*, maxY*: float
```

A 2D rectangle in the transformer's axis order and CRS units.
In longitude degrees, `minX > maxX` crosses the antimeridian.

### `GridUse`

```nim fragment
GridUse = object
  name*: string ## the file name PROJ looks for, such as "us_noaa_conus.tif", or the path
                ## a PROJ string gives; with a leading @ when the string marks the grid
                ## as one that may be absent
  path*: string              ## where it was found; "" when it is missing
  packageName*: string       ## the PROJ-data package that holds it, when PROJ knows
  url*: string               ## where PROJ's CDN offers it, when PROJ knows
  available*: bool           ## found in the context's grid directories, and not `damaged`
  damaged*: bool ## found at `path` but refused when opened: empty, not a TIFF under a
                 ## .tif name, or cut short. It counts as missing (`available` is false)
  openLicense*: bool         ## PROJ's database records an open licence for it
  directDownload*: bool      ## `url` is a direct download of this file
```

A grid file an operation needs.

### `Operation`

```nim fragment
Operation = object
  name*: string              ## its name
  definition*: string ## PROJ pipeline string; "" when PROJ cannot write one, and then it cannot
                      ## run the operation (`available` is false)
  accuracy*: Option[float] ## Stated accuracy in metres. If PROJ gives none, 0.0 for a lone conversion
                           ## between two CRS without an added datum shift (`+towgs84`, `+nadgrids`,
                           ## TOWGS84). Otherwise none means unknown.
  ballpark*: bool            ## a ballpark operation: datum differences ignored,
                             ## errors of metres to hundreds of metres
  available*: bool           ## PROJ can run it (every grid it needs is found)
  timeDependent*: bool       ## its result depends on the epoch (`Coord.t`)
  grids*: seq[GridUse]       ## the grid files it needs
  areaName*: string          ## the name of its area of use
  area*: Option[LonLatBox]   ## its area of use; none when unknown
```

A coordinate operation from the source CRS to the target CRS (both
normalized, so PROJ names it with its axis order steps, such as "axis
order change (2D) + NAD27 to NAD83 (1) + axis order change (2D)").

### `Outcome`

```nim fragment
Outcome = object
  points*: int               ## points in the call
  failed*: int               ## not transformed: +Inf (or NaN) out, or an error raised
  ballpark*: int             ## transformed by a ballpark operation
  outsideArea*: int          ## outside the stated area of use of the operation
                             ## used (its bounding box in the CRS of the point,
                             ## computed as PROJ does): transformed so, or refused
                             ## (`allowBallpark = false` where PROJ chose that
                             ## operation as its last resort, `refuseOutsideArea`)
  outsideCrs*: int ## outside every area of use the source or the target CRS
                   ## states (a compound CRS: its horizontal part; a bound CRS:
                   ## its base), once per point, including points refused for it by
                   ## `refuseOutsideArea`; a point refused for the operation's
                   ## area is not judged here. Not judged: a CRS that states no area, or
                   ## the world, and, with neither side in degrees from
                   ## Greenwich, one not projected with axes east, north.
  farOutsideCrs*: int ## of `outsideCrs`, those too far outside for `isClean`:
                      ## further west or east than the area is wide, or further
                      ## south or north than it is high, in degrees, from every
                      ## area that CRS states
  furthestOutsideCrs*: float ## about how far outside (metres) the furthest point of
                             ## `outsideCrs` is: to the nearest edge of its CRS's nearest
                             ## area, on a sphere of the Earth's size (within 1 %);
                             ## 0 when no point is outside
  noEpoch*: int ## by a time-dependent operation, without an epoch: at the
                ## operation's reference epoch
  heightUntransformed*: int ## successful points with z supplied from a 2D CRS into a CRS with
                            ## heights. Also counts nonzero z from a CRS with heights or geocentric
                            ## XYZ into a CRS with neither if the operation moves the point or is a
                            ## ballpark. To convert the height, use a destination with heights such
                            ## as `EPSG:2056+5728` and check its grid.
  unknownAccuracy*: int      ## by an operation of unknown stated accuracy
  worstAccuracy*: Option[float] ## the worst stated accuracy (metres) of the
                                ## operations used; none when none is known
  operation*: int ## the index in `candidates` of the operation every
                  ## transformed point used; -1 when none was transformed
                  ## or `mixed`; -2 when PROJ used an operation that is not
                  ## among the candidates (not seen: PROJ chooses from the
                  ## same search), counted in `unknownAccuracy`
  mixed*: bool               ## the points used more than one operation
```

What happened to the points of one transform call. The counts are of
points and overlap (a point can be both `ballpark` and
`heightUntransformed`). A failed point counts in `failed` and, when
refused for its area, in `outsideArea` or `outsideCrs`. `isClean` judges
them together.

A point outside the area of use of every other operation PROJ can run
gets a ballpark operation, whose area is the world, when there is one
(`ballpark`), else PROJ's last resort, the first operation that needs
no grid, wherever that is meant for (`outsideArea`).

### `Transformer`

```nim fragment
Transformer = object
```

Transforms coordinates from one CRS to another, through the operation
PROJ chooses for each point. Cannot be copied (move it). Belongs to the
thread of the context its CRS were made with.

### `=copy`

```nim fragment
proc `=copy`(dst: var Transformer; src: Transformer) {.error.}
```

A `Transformer` cannot be copied: move it.

### `=dup`

```nim fragment
proc `=dup`(src: Transformer): Transformer {.error.}
```

A `Transformer` cannot be copied: move it.

### `newTransformer`

```nim fragment
proc newTransformer(source, target: Crs; area = none(LonLatBox);
                    allowBallpark = true; onlyBest = false;
                    allowOtherAxes = false; refuseOutsideArea = false): Transformer
```

A transformer from `source` to `target`, which must come from the same
context.

* `area` narrows the operations to those whose area of use meets it,
  and is the place `betterAnywhere` judges. Points outside it are still
  transformed, by what remains (see `Outcome`).
* `allowBallpark = false` refuses ballpark operations, and refuses a
  point for which PROJ would take its last resort, an operation used
  outside its area of use (the transform raises, the array form gives
  +Inf and counts it failed): no better than a ballpark. PROJ judges
  areas only when it found more than one operation; a sole operation
  is used everywhere and is not refused for that.
* `refuseOutsideArea = true` refuses every point outside the stated
  area of use of the operation used, a sole operation's too, or flagged
  by `Outcome.outsideCrs` for the source or target CRS. Only
  `refuseOutsideArea` enables refusal for a CRS's own area.
* `onlyBest = true` refuses to fall back: a point for which the
  best-ranked operation cannot run fails, and creating fails when there
  is only one operation and it cannot run.
* `allowOtherAxes = true` accepts a CRS whose normalized axes are not
  east, north (and up), or whose angles are not in degrees, or whose
  scale factor is negative; refused with `ProjAxisError` otherwise. With
  a negative scale factor (ESRI:102470 to ESRI:102489) the axes state
  east, north and mean west, south: x grows to the west, y to the south.
  PROJ computes that only for a Transverse Mercator without a false
  easting or northing: with any other it computes no point.

Raises `ProjOperationError` when there is no operation, naming the grid
files the operations lack (at most five missing ones, every damaged one),
or when PROJ can write none of those it found as a pipeline, naming the
method it cannot compute: no option helps, another CRS for the same
place may (`findCrs`). Raises `ValueError` for an empty `Crs` or CRS of
two contexts. The grids are looked up now: a grid directory added to the
context later needs a new transformer.

Making one costs PROJ's search of the operations it can run, twice
(once for the list, once inside PROJ): 0.03 s for WGS 84 to UTM, 0.25 s
for NAD27 to NAD83, 0.12 s for EPSG:4979 (WGS 84, 3D) to EPSG:9518
(WGS 84 + EGM2008 height). The full search the report needs
(`candidates`) runs the first time a report is asked for: 0.13 s more for
NAD27 to NAD83, 3.6 s for EPSG:4979 to EPSG:9518 (release build, EPSG
v13.108); with `onlyBest` it runs at once, PROJ choosing from it, and
when creation fails it runs too, to name the grids.

Raises `ProjThreadError`, `ValueError`, `ProjOperationError`, `ProjAxisError`.

### `newTransformer`

```nim fragment
proc newTransformer(ctx: ProjContext; source, target: string;
                    area = none(LonLatBox); allowBallpark = true;
                    onlyBest = false; allowOtherAxes = false;
                    refuseOutsideArea = false): Transformer
```

A transformer between the CRS that `source` and `target` describe (see
`newCrs`). Raises `ProjDefinitionError` for a definition `newCrs`
refuses, else as the other `newTransformer`.

Raises `ProjThreadError`, `ValueError`, `ProjOperationError`, `ProjAxisError`, `ProjDefinitionError`.

### `newTransformer`

```nim fragment
proc newTransformer(ctx: ProjContext; source, target: Crs;
                    area = none(LonLatBox); allowBallpark = true;
                    onlyBest = false; allowOtherAxes = false;
                    refuseOutsideArea = false): Transformer
```

The plain `newTransformer`, for two CRS of `ctx`.

Raises `ProjThreadError`, `ValueError`, `ProjOperationError`, `ProjAxisError`.

### `isNil`

```nim fragment
proc isNil(t: Transformer): bool
```

True for a default or moved-from `Transformer`. Using one raises
`AssertionDefect`. Checks the thread otherwise.

Raises `ProjThreadError`.

### `source`

```nim fragment
proc source(t: Transformer): Crs
```

The CRS coordinates are transformed from, as given.

Raises `ProjThreadError`.

### `target`

```nim fragment
proc target(t: Transformer): Crs
```

The CRS coordinates are transformed to, as given.

Raises `ProjThreadError`.

### `sourceAxes`

```nim fragment
proc sourceAxes(t: Transformer): lent seq[Axis]
```

The axes of the source coordinates, in the order used here (x, y, z), as
the CRS states them: one with a negative scale factor states east, north
and means west, south (see `newTransformer`'s `allowOtherAxes`).

Raises `ProjThreadError`.

### `targetAxes`

```nim fragment
proc targetAxes(t: Transformer): lent seq[Axis]
```

The axes of the target coordinates, in the order used here (x, y, z), as
the CRS states them: one with a negative scale factor states east, north
and means west, south (see `newTransformer`'s `allowOtherAxes`).

Raises `ProjThreadError`.

### `area`

```nim fragment
proc area(t: Transformer): Option[LonLatBox]
```

The area of interest it was made with.

Raises `ProjThreadError`.

### `heightUntransformed`

```nim fragment
proc heightUntransformed(t: Transformer): bool
```

True when `transform` can report an untransformed height. From a 2D CRS
into one with heights, any supplied z is counted. From a CRS with
heights or geocentric XYZ into a CRS with neither, a supplied nonzero z
is counted if the operation moves the point or is a ballpark. A conversion
to WGS 84 / UTM carries GPS heights without a height warning.
`inverse` applies these rules with source and target swapped. The
per-point count is in `Outcome.heightUntransformed`. Use a destination
with a height axis, such as `EPSG:2056+5728`, and check for its grid.

Raises `ProjThreadError`.

### `candidates`

```nim fragment
proc candidates(t: Transformer): lent seq[Operation]
```

Every operation PROJ considered from `source` to `target` (within the
area of interest, if one was given), including those it cannot run
(`available == false`), for want of a grid or, with an empty
`definition`, because it cannot compute their method:

1. first the operations PROJ chooses from when it transforms, as its
   search without the operations needing a missing grid gives them;
   found when the transformer is made;
2. then those of its search with every grid it knows of counted as
   present, in its ranking, less those already listed: the full search,
   run the first time a report needs it (this call, `betterForLast`,
   `betterAt`, `betterIn`, `betterAnywhere`, `isBestAnywhere`,
   `missingGridsAnywhere`), or when the transformer is made with
   `onlyBest` (PROJ then chooses from it). From EPSG:4979 (WGS 84, 3D)
   to EPSG:9518 (WGS 84 + EGM2008 height) it takes 3.6 s (release build,
   EPSG v13.108).

Whenever the full search runs, it looks for grids in the directories the
context had when the transformer was made, not in those added since
(`addGridDirectory`).

The full search only appends: an index in this list (`used`,
`Outcome.operation`) means the same operation before and after it, and
every operation a transform uses is in the first part. Raises
`ProjOperationError` when the full search fails, and `ProjError` when the
embedded database cannot be opened again (after `addGridDirectory`); the
next call that needs the search tries again.

For each point PROJ takes, among the operations it runs whose area of
use (a bounding box, in the source CRS) holds the point, the one with
the best stated accuracy, and between equals the one with the smallest
area; if that one fails for the point it retries with the next (twice).
A ballpark operation's area is the world: it is taken where nothing
better holds the point. When no area holds it (no ballpark), PROJ uses
the first operation that needs no grid, wherever that is meant for.
`Outcome` reports which, per call or per point.

Raises `ProjThreadError`, `ProjError`, `ProjOperationError`.

### `betterAnywhere`

```nim fragment
proc betterAnywhere(t: Transformer): lent seq[Operation]
```

The operations PROJ cannot run, because a grid file is missing or damaged (see
their `grids`) or it cannot compute their method (an empty `definition`),
that would be strictly more accurate somewhere in the transformer's
`area` than every operation it can run there (or that
would replace no operation at all there, a ballpark or one outside its
area). Without an `area`, "somewhere" is anywhere in the world: a
missing Alaska grid is listed for a transformer used in Texas. Use
`betterForLast`, `betterIn` or `betterAt` for the place of the work. An empty
`definition` means PROJ cannot compute the method; then no grid helps, also
when one is listed; only another pair of systems does. Ballpark
operations are never listed; equal stated accuracy is not better. Runs the full
search if it has not run (see `candidates`).

Raises `ProjThreadError`, `ProjError`, `ProjOperationError`.

### `isBestAnywhere`

```nim fragment
proc isBestAnywhere(t: Transformer): bool
```

True when `betterAnywhere` is empty: no operation skipped for a missing
grid, or for a method PROJ cannot compute, would be more accurate anywhere
in the transformer's `area` (the world when none was given).

Raises `ProjThreadError`, `ProjError`, `ProjOperationError`.

### `missingGrids`

```nim fragment
proc missingGrids(ops: openArray[Operation]): seq[GridUse]
```

The grid files of `ops` that are missing, or there but `damaged`, each
once, in that order. To use one, put it in a folder, add that folder with
`addGridDirectory` and make a new transformer. A context remembers what it
found: after a file was added to one of its folders, or a damaged one was
replaced in place, make a new context, or add a folder to this one, before
the new transformer. A grid of an operation with an empty `definition`
does not help.

Raises nothing.

### `missingGridsAnywhere`

```nim fragment
proc missingGridsAnywhere(t: Transformer): seq[GridUse]
```

`missingGrids` of `betterAnywhere`.

Raises `ProjThreadError`, `ProjError`, `ProjOperationError`.

### `betterIn`

```nim fragment
proc betterIn(t: Transformer; place: LonLatBox): seq[Operation]
```

The operations PROJ cannot run, for a missing grid or a method it cannot
compute, that would be strictly more accurate somewhere in `place` than
every operation it can run there: `betterAnywhere` judged for `place`.

Raises `ProjThreadError`, `ProjError`, `ProjOperationError`.

### `betterAt`

```nim fragment
proc betterAt(t: Transformer; p: Coord): seq[Operation]
```

`betterIn` for the point `p`, given in the source CRS, as it is before
`transform`. Raises `ProjTransformError` when `p` is no place there (no
longitude and latitude, or a latitude beyond 90), as the result of the
transform often is, and what `candidates` raises when the full search
runs. With a projected source CRS, degrees passed by mistake are a place
near its false origin, and are not noticed. Ask `isBestAnywhere` first: it
needs no point. After a transform, `betterForLast` needs none either.

Raises `ProjThreadError`, `ProjTransformError`, `ProjError`, `ProjOperationError`.

### `betterIn`

```nim fragment
proc betterIn(t: Transformer; x, y: openArray[float]): seq[Operation]
```

`betterIn` for the bounding box, in longitude and latitude, of the
points (`x[i]`, `y[i]`) given in the source CRS (not across the
antimeridian). Ask before `transform` changes the arrays in place, or
`betterForLast` after it. Points that are no place there (see `betterAt`)
are left out; empty arrays give an empty list.

Raises `ProjTransformError` when points were given and none is a place, as
with a geocentric source, where X and Y without Z are none: use `betterAt`,
a box or `betterForLast`. Raises `ValueError` when `x` and `y` differ in
length, and what `candidates` raises when the full search runs.

Raises `ValueError`, `ProjThreadError`, `ProjTransformError`, `ProjError`, `ProjOperationError`.

### `betterForLast`

```nim fragment
proc betterForLast(t: Transformer): seq[Operation]
```

`betterIn` for the input extent of the last point, array or rectangle
transform in either direction. It finds operations a missing grid or
a method PROJ cannot compute keeps out that
would have been more accurate somewhere among them. It needs no point, so it
can be asked after arrays
were changed in place and after `inverse`, where `betterAt` cannot.

The points count that are a place in the CRS they came in, also those that
failed or were refused. NaN, infinity and a latitude beyond 90 are left
out, and so is a geocentric X, Y from arrays without z.

It judges one box in longitude and latitude that holds all of them, so
points far apart can list operations for places between them. The list may
hold more than the points need: it is built to lack none, for the place of
each point in the CRS it came in. Where the box in the CRS of the points goes
beyond the edge of the map, or the map bends too sharply along an edge of it,
it judges the whole world: so it can for points right beside a pole, where
the longitude turns too fast.

Raises `ProjTransformError` when no point was transformed yet, when the last
call had none, and when it cannot tell where any of them is, and what
`candidates` raises when the full search runs.

Raises `ProjThreadError`, `ProjTransformError`, `ProjError`, `ProjOperationError`.

### `transform`

```nim fragment
proc transform(t: Transformer; p: Coord): Coord
```

`p` in the target CRS. Raises `ProjTransformError` when PROJ cannot
transform it (outside the projection's or every operation's domain, a
NaN or infinite coordinate in) or when `allowBallpark = false`,
`refuseOutsideArea = true` or `onlyBest = true` refuses the point.
When PROJ fails on an operation that uses grids, the error names the grid files it found.
`lastOutcome` tells how it was transformed.

Raises `ProjThreadError`, `ProjTransformError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; p: Coord): Coord
```

`p`, given in the target CRS, back in the source CRS. Raises
`ProjTransformError` as `transform` does.

Raises `ProjThreadError`, `ProjTransformError`.

### `transformBounds`

```nim fragment
proc transformBounds(t: Transformer; b: Bounds; densify = 21): Bounds
```

Estimates the extent in the target CRS from PROJ's sampled edges and
interior. `densify` adds points per edge (0 to 10000). PROJ generally
needs at least 2 when the output is in longitude and latitude degrees.

For longitude degrees, give a crossing box with `minX > maxX`.
Split a crossing result into `[minX, 180]` and `[-180, maxX]`
with the same `minY` and `maxY` in each. If PROJ cannot sample a crossing
input, split the input at 180 degrees and call once for each side.

Raises `ValueError` for reversed limits other than a longitude crossing
or a `densify` outside 0 to 10000. A `ValueError` leaves the previous
`lastOutcome` in place. Raises `ProjTransformError` for a non-finite edge,
a sample that fails or is refused, or a rectangle PROJ cannot bound.
A non-finite edge or a refused wrapped input records one failure in
`lastOutcome`, and a rectangle PROJ refuses after every sample passed adds
one point and one failure, so the outcome is never clean. For a sample
failure, the error gives the first failing sample's x and y, how many
samples failed or were refused out of the total, and the CRS when the
sample was refused for its area of use.

Sampling uses z = 0 and no epoch. `lastOutcome` reports the audited
samples. Extrema between samples can fall beyond the returned bounds.

Raises `ProjThreadError`, `ProjTransformError`, `ValueError`.

### `inverseBounds`

```nim fragment
proc inverseBounds(t: Transformer; b: Bounds; densify = 21): Bounds
```

Estimates the extent in the source CRS, given a rectangle in the target
CRS. See `transformBounds` for sampling, antimeridian splitting,
`lastOutcome` and errors.

Raises `ProjThreadError`, `ProjTransformError`, `ValueError`.

### `lastOutcome`

```nim fragment
proc lastOutcome(t: Transformer): Outcome
```

The `Outcome` of the last point, array or rectangle transform in either
direction. Before the first, all counts are zero and `operation == -1`.

Raises `ProjThreadError`.

### `lastUsedOperation`

```nim fragment
proc lastUsedOperation(t: Transformer): Option[Operation]
```

The operation used for the last point of the last transform, with its
accuracy. Returns none before the first transform or if that point
failed or was refused. A rectangle PROJ refuses after sampling still returns
the operation of its last sample. Points far apart may use different
operations: see `Outcome`, or the array forms with `used`.

Raises `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y: var openArray[float]; epoch = NoEpoch): Outcome
```

Transforms the points (`x[i]`, `y[i]`) in place, with z = 0 and the
epoch `epoch` for all. A point that fails comes out as +Inf (PROJ's
HUGE_VAL) in x and y, or NaN for a NaN in. The first point judged
allocates the transformer's area caches. There is no allocation per point.
Raises `ValueError` when the arrays differ in length.

Raises `ValueError`, `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y, z: var openArray[float]; epoch = NoEpoch): Outcome
```

As the two-array `transform`, with heights `z` transformed too (a point
that fails comes out as +Inf in z as well).

Raises `ValueError`, `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y, z: var openArray[float];
               epochs: openArray[float]): Outcome
```

As the three-array `transform`, with an epoch per point (`NoEpoch` for
none).

Raises `ValueError`, `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y: var openArray[float];
               used: var openArray[int16]; epoch = NoEpoch): Outcome
```

As the two-array `transform`, and sets `used[i]` to the index in
`candidates` of the operation used for point i, -1 when it failed or
was refused, or -2 when PROJ used an operation that is not among the
candidates (not seen; counted in `unknownAccuracy`).

Raises `ValueError`, `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y, z: var openArray[float];
               used: var openArray[int16]; epoch = NoEpoch): Outcome
```

As the three-array `transform`, with `used` as in the two-array one.

Raises `ValueError`, `ProjThreadError`.

### `transform`

```nim fragment
proc transform(t: Transformer; x, y, z: var openArray[float];
               epochs: openArray[float]; used: var openArray[int16]): Outcome
```

As the three-array `transform` with an epoch per point, with `used` as
in the two-array one.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y: var openArray[float]; epoch = NoEpoch): Outcome
```

As the two-array `transform`, from the target CRS back to the source.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y, z: var openArray[float]; epoch = NoEpoch): Outcome
```

As the three-array `transform`, from the target CRS back to the source.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y, z: var openArray[float];
             epochs: openArray[float]): Outcome
```

As `transform` with an epoch per point, from the target CRS back.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y: var openArray[float];
             used: var openArray[int16]; epoch = NoEpoch): Outcome
```

As `transform` with `used`, from the target CRS back to the source.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y, z: var openArray[float];
             used: var openArray[int16]; epoch = NoEpoch): Outcome
```

As `transform` with heights and `used`, from the target CRS back.

Raises `ValueError`, `ProjThreadError`.

### `inverse`

```nim fragment
proc inverse(t: Transformer; x, y, z: var openArray[float];
             epochs: openArray[float]; used: var openArray[int16]): Outcome
```

As `transform` with an epoch per point and `used`, from the target CRS
back to the source.

Raises `ValueError`, `ProjThreadError`.

### `isClean`

```nim fragment
func isClean(o: Outcome): bool
```

No point failed, and none went through a ballpark operation, an
operation outside its area of use, a time-dependent one without an
epoch, or one of unknown accuracy. No point had an untransformed height
or was far outside the source's or the target's own area
(`farOutsideCrs`). A point a little outside is clean: `outsideCrs`
counts it, `furthestOutsideCrs` tells how far.

Raises nothing.
