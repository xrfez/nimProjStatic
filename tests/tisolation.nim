# No proj.db, proj.ini or grid on the disk is read but the grids in the
# context's grid directories: not through PROJ_DATA (the test runner points it
# at decoys), and no proj.db or proj.ini from a grid directory.

import std/[options, os, unittest]
import nimProjStatic
import fixtures

suite "isolation":
  let decoy = getTempDir() / "nimProjStatic-decoy"
  createDir(decoy)
  # Not databases: PROJ would fail on the first query if it opened them.
  writeFile(decoy / "proj.db", "not a database")
  writeFile(decoy / "proj.ini", "[general]\nnetwork = on\nonly_best_default = on\n")

  test "a grid directory holding a proj.db and a proj.ini":
    let ctx = newProjContext([decoy, gridDir])
    check ctx.newCrs("EPSG:2277").name == "NAD83 / Texas Central (ftUS)"
    # only_best_default = on would make this fail without the grid's twin;
    # network = on would make missing grids look available.
    let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
    check not t.isBestAvailable # Canada's and Alaska's grids are missing
    discard t.transform(Coord(x: -99.0, y: 30.0))

  test "PROJ_DATA is never searched":
    when defined(nimProjStaticRunner):
      # The runner put a proj.db, a proj.ini and us_noaa_conus.tif there.
      check fileExists(getEnv("PROJ_DATA") / "proj.db")
      check fileExists(getEnv("PROJ_DATA") / "us_noaa_conus.tif")
    let ctx = newProjContext()
    check ctx.databaseMetadata("EPSG.VERSION").len > 0
    let t = ctx.newTransformer("EPSG:32039", "EPSG:2277")
    check not t.isBestAvailable # the grid in PROJ_DATA is not seen
    discard t.transform(Coord(x: 2_100_000.0, y: 500_000.0))
    check t.lastUsedOperation.get.grids.len == 0
