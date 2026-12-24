import std/[typedthreads, unittest]
import nimProjStatic

const n = 4

proc work(res: ptr Coord) {.thread.} =
  # Every thread has its own context, and its own CRS and transformers.
  let ctx = newProjContext()
  let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
  var p: Coord
  for i in 0 ..< 1000:
    p = t.transform(Coord(x: -99.5, y: 30.5))
  res[] = p

type Foreign = object
  crs: ptr Crs
  transformer: ptr Transformer
  context: ptr ProjContext
  refused: int

proc useForeign(f: ptr Foreign) {.thread.} =
  # Objects of the main thread's context: each call must refuse, not crash.
  try:
    discard f.crs[].name
  except ProjThreadError:
    inc f.refused
  try:
    discard f.transformer[].transform(Coord(x: -99.0, y: 30.0))
  except ProjThreadError:
    inc f.refused
  try:
    discard f.transformer[].candidates.len # a field: no PROJ call
    discard f.transformer[].betterAt(Coord(x: -99.0, y: 30.0))
  except ProjThreadError:
    inc f.refused
  try:
    discard f.context[].newCrs("EPSG:4326")
  except ProjThreadError:
    inc f.refused
  # Every other entry point, the cheap accessors too (a Crs copy would
  # change a reference count that is not atomic).
  template refuses(body: untyped) =
    try:
      body
    except ProjThreadError:
      inc f.refused

  let t = f.transformer
  refuses:
    discard t[].source
  refuses:
    discard t[].target
  refuses:
    discard t[].sourceAxes.len
  refuses:
    discard t[].targetAxes.len
  refuses:
    discard t[].area
  refuses:
    discard t[].heightUntransformed
  refuses:
    discard t[].lastOutcome
  refuses:
    discard t[].lastUsedOperation
  refuses:
    discard t[].candidates.len # the search has run: still checked
  refuses:
    discard t[].isNil
  refuses:
    discard f.crs[].isNil
  refuses:
    discard f.context[].isNil
  refuses:
    discard f.context[].gridDirectories

suite "threads":
  test "a context per thread":
    var results: array[n, Coord]
    var threads: array[n, Thread[ptr Coord]]
    for i in 0 ..< n:
      createThread(threads[i], work, addr results[i])
    let here = newProjContext().newTransformer("EPSG:4326", "EPSG:32614").transform(
        Coord(x: -99.5, y: 30.5)
      )
    joinThreads(threads)
    for r in results:
      check r == here

  test "objects used on another thread raise ProjThreadError":
    # Shared by pointer, so the other thread owns nothing and destroys
    # nothing: what it may not do is call PROJ through them.
    let ctx = newProjContext()
    let crs = ctx.newCrs("EPSG:4326")
    let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
    discard t.candidates # the full search done here
    var f = Foreign(crs: addr crs, transformer: addr t, context: addr ctx)
    var th: Thread[ptr Foreign]
    createThread(th, useForeign, addr f)
    joinThread(th)
    check f.refused == 4 + 13
    check crs.name == "WGS 84" # still fine here
    check abs(t.transform(Coord(x: -99.0, y: 30.0)).x - 500_000.0) < 1e-6
