# nimProjStatic: where to read what

For people and for coding agents. Start here, read the one page your task needs.

| You want to | Read |
|---|---|
| use it for the first time | [guide/getting-started.md](guide/getting-started.md) |
| transform a map window or bounding box | [Map rectangles](guide/getting-started.md#map-rectangles) |
| get a more accurate result; a grid is reported missing | [guide/grids.md](guide/grids.md) |
| find a CRS by name or place; get EPSG codes for a WKT without one; read a code, WKT or a PROJ string; axis order and units | [guide/find-a-crs.md](guide/find-a-crs.md) |
| measure how far it is and in which direction; the area and perimeter of a ring on the ellipsoid; go a distance from a point; turn a distance on the map into one on the ground; the angle from grid north to true north | [guide/distances.md](guide/distances.md) |
| know what an error means, what it cannot do, the common mistakes, what a program gets | [limits.md](limits.md) |
| change the code; know how it is built inside; run the tests | [architecture.md](architecture.md) |
| build a program on Windows itself, or a Windows program from Linux | [guide/windows.md](guide/windows.md) |
| look up a function, a type or what it raises | [api.md](api.md) |
| understand the accuracy report, its cost, or whether an operation is the best | [accuracy.md](accuracy.md) |
| build PROJ yourself, share a build, use your own SQLite | [native-build.md](native-build.md) |
| know the licences and the EPSG terms of use | [THIRD-PARTY.md](../THIRD-PARTY.md) |
| work on the package without installing its tools | [the container](../contrib/devcontainer/README.md) |

`nim docs`, in a checkout, writes the API reference as HTML into `htmldocs/`.

The `nim` examples in these pages are whole programs: copy one and it runs. The test suite
runs them. A block that is only a piece of a program is marked `nim fragment` in the source.
