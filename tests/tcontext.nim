# What a context holds: its folders, its life, and PROJ's log and error number,
# which belong to one call: a failure never shows those of an earlier one.
#
# Seen to fail: "a failure shows nothing of an earlier one" with the reset of
# PROJ's error number removed from `clearLog`, and with `clearLog` removed from
# `complete` (a report's full search), and with `clearLog` removed from `deprecated`
# (the number 4096 of a lookup that found nothing, which `checkOwnReason` checks).

import std/[os, options, unittest]
import nimProjStatic
import nimProjStatic/private/[abi, abiidentify, core] # the injected failures
import fixtures

const engineering = """ENGCRS["site", EDATUM["peg"], CS[Cartesian,2], AXIS["x",east],
  AXIS["y",north], LENGTHUNIT["metre",1]]"""

const unknownCode = """GEOGCRS["mine", DATUM["d", ELLIPSOID["e",6378137,298.257223563]],
  CS[ellipsoidal,2], AXIS["longitude",east], AXIS["latitude",north],
  ANGLEUNIT["degree",0.0174532925199433], ID["EPSG",999999]]"""

type
  Failure = tuple[code: int, msg: string]
  EarlierError = enum
    ## Failures made on the context before the checked call: three of PROJ's
    ## own, and one that `scaleFactors` raises before PROJ is asked.
    noEarlier
    garbageText
    outOfDomain
    noGdalWkt
    geographicScale

proc earlierError(ctx: ProjContext, kind: EarlierError) =
  ## Makes the failure `kind` names, and catches it.
  case kind
  of noEarlier:
    discard
  of garbageText:
    expect ProjDefinitionError:
      discard ctx.newCrs("garbage text")
  of outOfDomain:
    expect ProjTransformError:
      discard
        ctx.newTransformer("EPSG:4326", "EPSG:32614").transform(Coord(x: 1e6, y: 1e6))
  of noGdalWkt:
    expect ProjError:
      discard ctx.newCrs("EPSG:4979").toWkt(wkt1Gdal)
  of geographicScale:
    expect ValueError:
      discard ctx.newCrs("EPSG:4326").scaleFactors(-99.0, 30.0)

template checkOwnReason(what: string, setup, call: untyped) =
  ## `call`, which fails, gives the same number and message on a context where
  ## each kind of PROJ failure came first, and where a lookup that `deprecated`
  ## made found nothing left no number (PROJ logs that, and raises no error), as
  ## on one without any of them. None of these leaves anything on the context: a
  ## failed call of PROJ itself, just before `call`, leaves a number and a
  ## message, which `call` has to clear.
  block:
    proc failureOf(earlier: EarlierError): Failure =
      let ctx {.inject.} = newProjContext()
      let unknown = ctx.newCrs(unknownCode)
      setup
      if earlier != noEarlier:
        ctx.earlierError earlier
        check not unknown.deprecated
        check proj_context_errno(ctx.state.handle) == 0
        check proj_create(ctx.state.handle, "garbage text") == nil
        check proj_context_errno(ctx.state.handle) != 0
      result = (-1, "")
      try:
        call
      except ProjError as e:
        result = (e.code, e.msg)

    let alone = failureOf(noEarlier)
    checkpoint what & ", alone: " & $alone
    check alone.code != -1
    for earlier in garbageText .. geographicScale:
      checkpoint what & ", after " & $earlier
      check failureOf(earlier) == alone

proc makeTransformer(): Transformer =
  # The context ends here; the transformer must keep PROJ's context alive.
  let ctx = newProjContext()
  result = ctx.newTransformer("EPSG:4326", "EPSG:32614")

proc makeCrs(): Crs =
  let ctx = newProjContext()
  result = ctx.newCrs("EPSG:2277")

suite "context":
  # Seen to fail with the PROJ and EPSG metadata expected for recipe 6.
  test "version and embedded database":
    check projVersion() == "9.9.1"
    let ctx = newProjContext()
    check ctx.databaseMetadata("EPSG.VERSION") == "v13.108"
    check ctx.databaseMetadata("EPSG.DATE") == "2026-11-30"
    check ctx.databaseMetadata("PROJ.VERSION") == "9.9.1"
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

  test "a failure shows nothing of an earlier one":
    checkOwnReason "newCrs":
      discard
    do:
      discard ctx.newCrs("EPSG:99999999")
    checkOwnReason "newTransformer":
      let site = ctx.newCrs(engineering)
      let wgs84 = ctx.newCrs("EPSG:4326")
    do:
      discard newTransformer(site, wgs84, allowOtherAxes = true)
    checkOwnReason "transform":
      let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    do:
      discard t.transform(Coord(x: 1e6, y: 1e6))
    checkOwnReason "transform with no operation for the point":
      let t = ctx.newTransformer("EPSG:4267", "EPSG:4269", onlyBest = true)
    do:
      discard t.transform(Coord(x: -99.0, y: 30.0))
    checkOwnReason "ellipsoid":
      let height = ctx.newCrs("EPSG:5703")
    do:
      discard height.ellipsoid
    checkOwnReason "toWkt":
      let c = ctx.newCrs("EPSG:4979")
    do:
      discard c.toWkt(wkt1Gdal)
    checkOwnReason "toProjString":
      let site = ctx.newCrs(engineering)
    do:
      discard site.toProjString
    checkOwnReason "scaleFactors":
      let utm = ctx.newCrs("EPSG:32614")
    do:
      discard utm.scaleFactors(1000, 0)
    when defined(nimProjStaticRunner):
      checkOwnReason "getEpsgMatches":
        let utm = ctx.newCrs("+proj=utm +zone=14 +datum=WGS84 +type=crs")
      do:
        failIdentifyRead = true
        try:
          discard utm.getEpsgMatches
        finally:
          failIdentifyRead = false
      checkOwnReason "candidates":
        let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
      do:
        failFullSearches = 1
        discard t.candidates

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
