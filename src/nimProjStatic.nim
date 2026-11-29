## PROJ coordinate transformations for Nim, with PROJ and its EPSG database
## compiled in: a program using this package needs no PROJ installation and
## never reads a `proj.db` from the disk.
##
## * `context`: `ProjContext`, one per thread; grid directories.
## * `crs`: `Crs` from "EPSG:nnnn", WKT or a PROJ string.
## * `transform`: `Transformer`: points and arrays, forward and inverse, in
##   longitude/easting, latitude/northing order always; and which operation
##   was used, its accuracy, and the better ones skipped for a missing grid.
## * `errors`: `ProjError` and its subtypes.
runnableExamples:
  let ctx = newProjContext()
  let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM 14N
  let p = t.transform(Coord(x: -99.5, y: 30.5))         # longitude, latitude
  doAssert abs(p.x - 452_019.44) < 0.01
  doAssert t.isBestAvailable

import nimProjStatic/[context, crs, errors, transform]

export context, crs, errors, transform
