# nimProjStatic

Coordinate transformations in Nim with [PROJ](https://proj.org) compiled into your program.
PROJ, SQLite and PROJ's EPSG database are linked statically. The program needs no PROJ
installation and never reads a `proj.db` from the disk.

A wrapper that loads a system PROJ runs whatever version and data the machine has. Here they
are fixed when you compile: PROJ 9.9.0, EPSG dataset v13.102.

- **It says how good each result is.** PROJ quietly uses a coarser operation when the best one
  needs a grid file that is not there. NAD27 to NAD83 in Texas without `us_noaa_conus.tif`
  differs by 2.18 m at the test point
  ([tests/tgrids.nim](tests/tgrids.nim)). Every transform tells which operation it used and
  its stated accuracy, and flags ballpark results, points outside the area of use of the
  operation or either CRS, missing epochs and untransformed heights. It also names the better
  operations a missing grid keeps out, and where. The operation reported is checked point by
  point against PROJ's own record ([tests/tsweep.nim](tests/tsweep.nim)).
- **It reads only what you name.** Grids come from directories you give at run time. Network
  access is not compiled in: a missing grid is reported, never fetched.
- **x is east and y north**, whatever axis order the CRS itself defines. A CRS for which that
  would be false is refused unless you ask for it.
- **Arrays in place.** Transform arrays of x, y, z and epochs with no allocation per point.
  The first point judged allocates the transformer's area caches.
- **CRS** from `"EPSG:nnnn"`, WKT or a PROJ string, with name, identifier, axes and WKT out. EPSG codes are suggested
  for a CRS without one, and the database's CRS can be listed.

Linux (x86-64, aarch64) and Windows (x86-64, [cross-built with zig](docs/guide/windows.md)).

## Install

Needs Nim 2.2.0 or newer. The package is not on Nimble. In your nimble file:

```nim fragment
requires "https://github.com/xrfez/nimProjStatic#v0.2.0"
```

The same line makes it an Atlas dependency. With a checkout, pass
`--path:<checkout>/src` to the compiler.

The first compile builds PROJ by itself, which takes some minutes. It needs a C and a C++17
compiler, CMake and a network connection: see
[the first compile](docs/guide/getting-started.md#the-first-compile), or
[build it ahead of time](docs/native-build.md#running-it-yourself).

## Example

```nim
import nimProjStatic

let ctx = newProjContext() # one per thread
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM zone 14N
let p = t.transform(Coord(x: -99.5, y: 30.5)) # longitude, latitude
echo p.x, " ", p.y # 452019.4386299148 3374297.773488278
doAssert abs(p.x - 452_019.44) < 0.01
doAssert t.lastOutcome.isClean
```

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
