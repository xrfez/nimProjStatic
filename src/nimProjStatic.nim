## PROJ coordinate transformations for Nim, with PROJ and its EPSG database
## compiled in: a program using this package needs no PROJ installation and
## never reads a `proj.db` from the disk.
##
## * `context`: `ProjContext`, one per thread; grid directories.
## * `crs`: `Crs` from "EPSG:nnnn", WKT or a PROJ string.
## * `catalog`: the CRS in the database (`crsCatalog`), and `findCrs`, by name or place.
## * `identify`: `getEpsgMatches`, EPSG codes suggested for a CRS without one.
## * `transform`: `Transformer`: points and arrays, forward and inverse, x
##   east and y north (a CRS for which that would be false is refused unless
##   asked for); per call, how the points were transformed (`Outcome`); and
##   the better operations a missing grid keeps out, or one PROJ cannot compute
##   (no grid helps, also when one is listed), where they would apply.
## * `factors`: `scaleFactors`, the scale and convergence of a projected CRS
##   at a place.
## * `geodesic`: `geodesic`, `geodesicPoint` and `geodesicArea`: distance,
##   direction, and the area and perimeter of a ring, on the ellipsoid.
## * `errors`: `ProjError` and its subtypes.
runnableExamples:
  let ctx = newProjContext()
  let t = ctx.newTransformer("EPSG:4326", "EPSG:32614") # WGS 84 -> UTM 14N
  let p = t.transform(Coord(x: -99.5, y: 30.5)) # longitude, latitude
  doAssert abs(p.x - 452_019.44) < 0.01
  doAssert t.lastOutcome.isClean and t.isBestAnywhere

import
  nimProjStatic/[catalog, context, crs, errors, factors, geodesic, identify, transform]

export catalog, context, crs, errors, factors, geodesic, identify, transform
