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

suite "threads":
  test "a context per thread":
    var results: array[n, Coord]
    var threads: array[n, Thread[ptr Coord]]
    for i in 0 ..< n:
      createThread(threads[i], work, addr results[i])
    let here = newProjContext().newTransformer("EPSG:4326", "EPSG:32614").transform(
      Coord(x: -99.5, y: 30.5))
    joinThreads(threads)
    for r in results:
      check r == here
