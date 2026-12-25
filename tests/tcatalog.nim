## Runs alone: it prints how long a full listing takes.
import std/[monotimes, options, strutils, times, typedthreads, unittest]
import nimProjStatic

type Foreign = object
  ctx: ptr ProjContext
  refused: bool

proc useForeign(f: ptr Foreign) {.thread.} =
  try:
    discard f.ctx[].crsCatalog()
  except ProjThreadError:
    f.refused = true

suite "crs catalog":
  let ctx = newProjContext()

  test "the EPSG projected systems":
    let all = ctx.crsCatalog(kinds = {ckProjected})
    check all.len > 5000
    var found = false
    for i in all:
      check i.kind == ckProjected
      check i.authority == "EPSG"
      check not i.deprecated
      if i.id == "EPSG:2278":
        found = true
        check i.name == "NAD83 / Texas South Central (ftUS)"
        check i.code == "2278"
        check i.area.isSome
        let a = i.area.get
        check a.west < a.east and a.south < a.north
        check a.west > -110 and a.east < -90 # Texas
        check i.areaName.len > 0
        check i.projectionMethod.len > 0
    check found

  test "the default is projected and geographic 2D":
    let all = ctx.crsCatalog()
    var proj, geo: int
    for i in all:
      case i.kind
      of ckProjected:
        inc proj
      of ckGeographic2D:
        inc geo
      else:
        check false
    check proj > 5000 and geo > 100

  test "deprecated entries only when asked":
    for i in ctx.crsCatalog():
      check not i.deprecated
    let with = ctx.crsCatalog(deprecated = true)
    var n = 0
    for i in with:
      if i.deprecated:
        inc n
    check n >= 1
    check with.len > ctx.crsCatalog().len

  test "geographic 2D only":
    let geo = ctx.crsCatalog(kinds = {ckGeographic2D})
    var found = false
    for i in geo:
      check i.kind == ckGeographic2D
      if i.id == "EPSG:4326":
        found = true
        check i.name == "WGS 84"
    check found

  test "every kind, and every authority":
    check ctx.crsCatalog(kinds = {}).len > ctx.crsCatalog().len
    check ctx.crsCatalog(authority = "").len >= ctx.crsCatalog().len
    check ctx.crsCatalog(authority = "NOSUCH").len == 0

  test "EPSG codes in the all-authority catalogue ascend numerically":
    # Seen to fail when the EPSG codes were compared as text.
    var previous = 0
    for info in ctx.crsCatalog(kinds = {}, authority = ""):
      if info.authority == "EPSG":
        let code = parseInt(info.code)
        check previous <= code
        previous = code
    check previous > 0

  test "each kind is the matching part of the full list":
    let full = ctx.crsCatalog(kinds = {}, deprecated = true)
    for k in CrsKind:
      var want: seq[string]
      for i in full:
        if i.kind == k:
          want.add i.id
      var got: seq[string]
      for i in ctx.crsCatalog(kinds = {k}, deprecated = true):
        check i.kind == k
        got.add i.id
      check got == want
      check got.len > 0

  test "celestial bodies":
    # IAU_2015 also holds a few systems of the Earth: only the other bodies
    # go when `body` is "Earth".
    let earth = ctx.crsCatalog(authority = "", kinds = {})
    let every = ctx.crsCatalog(authority = "", kinds = {}, body = "")
    check every.len > earth.len + 1000
    check ctx.crsCatalog(authority = "", kinds = {}, body = "Earth").len == earth.len

  test "an entry makes its CRS":
    let all = ctx.crsCatalog(kinds = {ckProjected})
    check ctx.newCrs(all[0].id).id == all[0].id
    check ctx.newCrs(all[^1].id).id == all[^1].id

  test "listing time (printed)":
    let t0 = getMonoTime()
    let all = ctx.crsCatalog()
    echo "  full listing of ",
      all.len, " entries: ", (getMonoTime() - t0).inMilliseconds, " ms"

  test "another thread refuses with ProjThreadError":
    var f = Foreign(ctx: addr ctx)
    var th: Thread[ptr Foreign]
    createThread(th, useForeign, addr f)
    joinThread(th)
    check f.refused
