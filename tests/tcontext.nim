import std/[os, options, unittest]
import nimProjStatic
import fixtures

proc makeTransformer(): Transformer =
  # The context ends here; the transformer must keep PROJ's context alive.
  let ctx = newProjContext()
  result = ctx.newTransformer("EPSG:4326", "EPSG:32614")

proc makeCrs(): Crs =
  let ctx = newProjContext()
  result = ctx.newCrs("EPSG:2277")

suite "context":
  test "version and embedded database":
    check projVersion() == "9.9.0"
    let ctx = newProjContext()
    check ctx.databaseMetadata("EPSG.VERSION").len > 0
    check ctx.databaseMetadata("PROJ.VERSION").len > 0
    check ctx.databaseMetadata("no such key") == ""

  test "grid directories are absolute, in order, and must exist":
    var ctx = newProjContext([gridDir])
    check ctx.gridDirectories == @[gridDir]
    ctx.addGridDirectory(testsDir)
    check ctx.gridDirectories == @[gridDir, testsDir]
    expect ValueError:
      ctx.addGridDirectory(testsDir / "no such directory")
    expect ValueError:
      discard newProjContext([testsDir / "no such directory"])
    check ctx.gridDirectories.len == 2

  test "relative grid directories are made absolute":
    let here = getCurrentDir()
    setCurrentDir(testsDir)
    try:
      let ctx = newProjContext(["data/grids"])
      check ctx.gridDirectories == @[gridDir]
    finally:
      setCurrentDir(here)

  test "objects outlive the ProjContext they were made with":
    let t = makeTransformer()
    let p = t.transform(Coord(x: -99.0, y: 30.0))
    check abs(p.x - 500_000.0) < 1e-6
    check t.lastUsedOperation.isSome
    let c = makeCrs()
    check c.name == "NAD83 / Texas Central (ftUS)"
    check c.toWkt.len > 0

  test "a context can be moved":
    var a = newProjContext()
    let b = move a
    check b.newCrs("EPSG:4326").name == "WGS 84"

  test "a transformer can be moved":
    let ctx = newProjContext()
    var a = ctx.newTransformer("EPSG:4326", "EPSG:3857")
    let b = move a
    check abs(b.transform(Coord(x: 1.0, y: 0.0)).x - 111_319.49) < 0.01
    var list: seq[Transformer]
    list.add ctx.newTransformer("EPSG:4326", "EPSG:32614")
    list.add ctx.newTransformer("EPSG:4326", "EPSG:32615")
    check list[1].target.id == "EPSG:32615"

  test "an empty or moved-from object is a Defect to use, even with -d:danger":
    var t: Transformer
    check t.isNil
    expect AssertionDefect:
      discard t.lastOutcome
    expect AssertionDefect:
      discard t.lastUsedOperation
    expect AssertionDefect:
      discard t.transform(Coord(x: 1.0, y: 2.0))
    expect AssertionDefect:
      discard t.source
    expect AssertionDefect:
      discard t.candidates
    var a = newProjContext().newTransformer("EPSG:4326", "EPSG:32614")
    check not a.isNil
    let b = move a
    check a.isNil and not b.isNil
    expect AssertionDefect:
      discard a.lastUsedOperation
    check b.lastOutcome.points == 0
    var c = newProjContext()
    check not c.isNil
    let d = move c
    check c.isNil
    expect AssertionDefect:
      discard c.gridDirectories
    check d.gridDirectories.len == 0
    var e: Crs
    expect AssertionDefect:
      discard e.name
