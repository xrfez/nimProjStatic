# No proj.db, proj.ini or grid on the disk is read but the grids in the
# context's grid directories: not through PROJ_DATA or PROJ_AUX_DB (the test
# runner points them at decoys), not from the working directory (the runner
# runs every test in its decoy directory), and no proj.db or proj.ini from a
# grid directory.

import std/[options, os, tempfiles, unittest]
import nimProjStatic
import fixtures, crtimports

const conus = "us_noaa_conus.tif"

proc usesGrid(ctx: ProjContext, source, target: string, p: Coord): bool =
  # Whether the operation used for p needs a grid (one was found).
  let t = ctx.newTransformer(source, target)
  discard t.transform(p)
  t.lastUsedOperation.get.grids.len > 0

suite "isolation":
  let decoy = getTempDir() / "nimProjStatic-decoy"
  createDir(decoy)
  # Not databases: PROJ would fail on the first query if it opened them.
  writeFile(decoy / "proj.db", "not a database")
  writeFile(decoy / "proj.ini", "[general]\nnetwork = on\nonly_best_default = on\n")
  let texas = Coord(x: -99.0, y: 30.0)

  test "a grid directory holding a proj.db and a proj.ini":
    let ctx = newProjContext([decoy, gridDir])
    check ctx.newCrs("EPSG:2277").name == "NAD83 / Texas Central (ftUS)"
    # only_best_default = on would make this fail without the grid's twin;
    # network = on would make missing grids look available.
    check ctx.usesGrid("EPSG:4267", "EPSG:4269", texas)

  test "PROJ_DATA is never searched":
    when defined(nimProjStaticRunner):
      # The runner put a proj.db, a proj.ini and us_noaa_conus.tif there.
      check fileExists(getEnv("PROJ_DATA") / "proj.db")
      check fileExists(getEnv("PROJ_DATA") / conus)
    let ctx = newProjContext()
    check ctx.databaseMetadata("EPSG.VERSION").len > 0
    check not ctx.usesGrid(
      "EPSG:32039", "EPSG:2277", Coord(x: 2_100_000.0, y: 500_000.0)
    )

  test "the working directory is never searched":
    # PROJ, built with its files embedded, retries a grid's bare name (in the
    # working directory) when the search paths fail.
    let here = getCurrentDir()
    setCurrentDir(gridDir)
    try:
      check fileExists(conus)
      check not newProjContext().usesGrid("EPSG:4267", "EPSG:4269", texas)
      check newProjContext([gridDir]).usesGrid("EPSG:4267", "EPSG:4269", texas)
    finally:
      setCurrentDir(here)

  test "PROJ_AUX_DB is never read":
    # A database named there would add CRS; a bad name would make every
    # context fail.
    when defined(nimProjStaticRunner):
      check getEnv("PROJ_AUX_DB").len > 0
    let before = getEnv("PROJ_AUX_DB")
    try:
      for bad in [decoy / "proj.db", decoy / "no such.db"]:
        putEnv("PROJ_AUX_DB", bad)
        let ctx = newProjContext()
        check ctx.newCrs("EPSG:4326").name == "WGS 84"
    finally:
      putEnv("PROJ_AUX_DB", before)

  test "a grid named by an absolute path outside the grid directories":
    let inside = gridDir / conus
    let escaped = gridDir & "/../grids/" & conus # os.`/` would remove the ".."
    proc works(ctx: ProjContext, grid: string): bool =
      let t = newTransformer(
        ctx.newCrs("+proj=longlat +ellps=clrk66 +nadgrids=" & grid & " +type=crs"),
        ctx.newCrs("EPSG:4269"),
      )
      try:
        discard t.transform(texas)
        result = true
      except ProjTransformError:
        result = false

    check not newProjContext().works(inside)
    check newProjContext([gridDir]).works(inside)
    # ".." could lead anywhere: refused even when it leads back inside.
    check not newProjContext([gridDir]).works(escaped)
    check not newProjContext([gridDir]).works("/etc/passwd")

  test "PROJ's files compiled into the library are found":
    # The init file "nad27" is one (proj.ini is another).
    let ctx = newProjContext()
    let c = ctx.newCrs("+init=nad27:4204 +type=crs") # Texas South Central
    # Its origin there: lon_0=-99 lat_0=27d50, x_0=609601.2192024384 (metres).
    let p = newTransformer(ctx.newCrs("EPSG:4267"), c).transform(
        Coord(x: -99.0, y: 27.0 + 50.0 / 60.0)
      )
    check abs(p.x - 609_601.2192024384) < 1e-6 and abs(p.y) < 1e-6

  test "this program, which has threads, runs on one C runtime on Windows":
    # Seen to fail with " -lucrt" alone in private/abi.nim (_lock, _unlock,
    # printf, getc and more), and without its -Wl,-u,pthread_create, -l:libpthread.a,
    # -lmingwex, -lmingw32 or last -lucrt, each taken out alone.
    when defined(windows) and defined(gcc):
      check compileOption("threads")
      check foreignCrtImports(getAppFilename()) == newSeq[string]()

  test "the check of the C runtime reads what any binutils prints":
    # Seen to fail when only rows of three fields are read, when a table without
    # rows is accepted, when reading goes on after a table's empty line or into
    # another library's table, and when a program without msvcrt.dll is refused.
    const
      three = "Hint/Ord Member-Name Bound-To"
      four = "Ordinal  Hint  Member-Name  Bound-To"
    let dir = createTempDir("nimProjStatic-", "-table")
    try:
      proc read(library, heading, rows: string): seq[string] =
        writeFile(
          dir / "table.txt",
          "\tDLL Name: KERNEL32.dll\n\tvma:  " & heading &
            "\n\t1104e8a\t  670  Sleep\n\n" & "\tDLL Name: " & library & "\n\tvma:  " &
            heading & "\n" & rows &
            "\n\nThe Function Table\nvma:  Begin End\n 1000 2000 3000\n",
        )
        foreignCrtNames(dir / "table.txt")

      check read(
        "msvcrt.dll", three, "\t1104e94\t  670  _setjmp\n\t1104e9e\t   92  _lock"
      ) == @["_lock"]
      check read(
        "msvcrt.dll", four,
        "\t01104e94  <none>  029e  _setjmp\n\t01104e9e  <none>  005c  _lock",
      ) == @["_lock"]
      check read("USER32.dll", three, "\t1104e94\t  670  GetDC") == newSeq[string]()
      expect AssertionDefect:
        discard read("msvcrt.dll", three, "")
    finally:
      removeDir(dir)

  test "a link in a grid directory is followed only to a grid directory":
    when not defined(windows): # links need privileges there
      let dir = createTempDir("nimProjStatic-", "-links")
      try:
        createSymlink(gridDir / conus, dir / "link.tif")
        createSymlink(gridDir, dir / "linkeddir")
        proc works(ctx: ProjContext, grid: string): bool =
          let t = newTransformer(
            ctx.newCrs("+proj=longlat +ellps=clrk66 +nadgrids=" & grid & " +type=crs"),
            ctx.newCrs("EPSG:4269"),
          )
          try:
            discard t.transform(texas)
            result = true
          except ProjTransformError:
            result = false

        # The link leads out of the only grid directory: refused.
        check not newProjContext([dir]).works("link.tif")
        check not newProjContext([dir]).works(dir / "link.tif")
        # It leads into another grid directory: followed.
        check newProjContext([dir, gridDir]).works("link.tif")
        # A grid directory that is itself a link.
        check newProjContext([dir / "linkeddir"]).works(conus)
      finally:
        removeDir(dir)
