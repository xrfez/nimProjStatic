# nimProjStatic

Coordinate transformations in Nim with [PROJ](https://proj.org), SQLite and the EPSG database
linked into your program, which needs no PROJ installed.

```nim
import nimProjStatic

let ctx = newProjContext() # one per thread
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM zone 14N
let p = t.transform(Coord(x: -99.5, y: 30.5)) # longitude, latitude
echo p.x, " ", p.y # 452019.4386299148 3374297.773488278
doAssert abs(p.x - 452_019.44) < 0.01
doAssert t.lastOutcome.isClean # no warning
doAssert t.isBestAnywhere # no missing grid file would do better
```

| Task | Call |
|---|---|
| convert points or arrays between two systems | [`newTransformer`](docs/api.md#newtransformer-1), [`transform`](docs/api.md#transform), [`inverse`](docs/api.md#inverse) |
| know how good the result is | [`lastOutcome`](docs/api.md#lastoutcome): its [`worstAccuracy`](docs/api.md#outcome) in metres; [`isClean`](docs/api.md#isclean) means no warning, not the best result ([`isBestAnywhere`](docs/api.md#isbestanywhere) tells that; false may be about another place, [`betterAt`](docs/api.md#betterat) tells) |
| see which grid file would make it better, and where | [`betterForLast`](docs/api.md#betterforlast) (the points of the last call, also after arrays changed in place), [`betterAt`](docs/api.md#betterat) (a point in the source CRS, not the result), [`missingGrids`](docs/api.md#missinggrids) |
| measure a distance and a direction on the ellipsoid; compare a map distance with it | [`geodesic`](docs/api.md#geodesic-1), [`geodesicPoint`](docs/api.md#geodesicpoint), [`scaleFactors`](docs/api.md#scalefactors-1) |
| find a system by its name or place | [`findCrs`](docs/api.md#findcrs) |
| get suggested EPSG codes for a file's WKT | [`newCrs`](docs/api.md#newcrs), then [`getEpsgMatches`](docs/api.md#getepsgmatches) |
| read what a system is, given as a code, a name, WKT or a PROJ string (with `+type=crs`) | [`newCrs`](docs/api.md#newcrs), then [`name`](docs/api.md#name), [`id`](docs/api.md#id-1), [`axes`](docs/api.md#axes), [`toWkt`](docs/api.md#towkt) |

To transform heights, use a destination with a height axis and check that any required grid is available.
The accuracy report flags supplied heights that the destination cannot hold. See
[Heights](docs/limits.md#what-it-cannot-do).

Why this one:

- PROJ 9.9.1 and EPSG dataset v13.108, fixed when you compile, not what the machine has.
- Grids are read only from folders you name; no system PROJ data is read.
- x is east and y north; a CRS for which that is false is refused unless you allow it.
- It says when a result is coarse: NAD27 to NAD83 in Texas without `us_noaa_conus.tif` is
  2.18 m from the grid's result at the [test point](tests/tgrids.nim).
- Arrays are transformed in place, with no allocation per point.

Not here ([limits](docs/limits.md)): network access or grid downloads, PROJ pipelines, systems
other than Linux (x86-64, aarch64) and Windows (x86-64, [cross-built](docs/guide/windows.md)).

Cost:

- The first compile takes minutes and needs CMake, a C++ compiler and a network connection.
- About 17 MiB is added to the program.

## Install

Needs Nim 2.2.0 or newer. The package is not on Nimble. In your nimble file:

```nim fragment
requires "https://github.com/xrfez/nimProjStatic#v0.3.0"
```

The same line makes it an Atlas dependency. With a checkout, pass `--path:<checkout>/src` to
the compiler.

See [the first compile](docs/guide/getting-started.md#the-first-compile) for all it needs, or
[build PROJ ahead of time](docs/native-build.md#running-it-yourself).

## Learn more

[docs/index.md](docs/index.md) says which page to read for what. It is for people and for
coding agents.

## Tests

`nim test` runs the tests, `nim testRelease` runs them in release and danger builds, and
`nim fmt` formats with nph 0.7.0 (the Linux x86-64 tests check it).
[contrib/devcontainer](contrib/devcontainer/README.md) is a container that builds and tests
the package without installing Nim, CMake or a compiler.

## Licence

MIT (see [LICENSE](LICENSE)). Programs built with this package contain PROJ (MIT), SQLite
(public domain), libtiff and zlib (permissive licences) and the EPSG dataset.
[THIRD-PARTY.md](THIRD-PARTY.md) lists them, and the licences of the code inside PROJ.

The EPSG Geodetic Parameter Dataset embedded in programs built with this package is owned by
IOGP (the International Association of Oil and Gas Producers) and is used under its Terms of
Use, which anyone redistributing such a program must pass on: see
[THIRD-PARTY.md](THIRD-PARTY.md#epsg-geodetic-parameter-dataset).
