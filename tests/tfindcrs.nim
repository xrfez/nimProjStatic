## `findCrs`: by words, by place, or both.
##
## Seen to fail, one at a time, with each of these broken in catalog.nim or
## private/box.nim: a word test that asks for any word instead of all, or one
## that minds case; no name-equal-first; no area test; an edge left out; a
## box's antimeridian crossing ignored; no `normalLon`; no second try at 180;
## a CRS without an area listed; the blanks of the words and of each name not
## evened out before the equal-name test (`whole` and the name, catalog.nim);
## an edge at 0..360 missed without the tolerance of `edgeTolerance`, the
## tolerance not held across the antimeridian, or made wider than 1e-9 degrees
## (box.nim); the other names out of order; the place's `z` read; each `ValueError`
## guard; `deprecated`, `kinds` or `authority` not passed on; another thread's
## `ProjThreadError` swallowed.

import std/[options, sequtils, strutils, typedthreads, unittest]
import nimProjStatic

type Foreign = object
  ctx: ptr ProjContext
  refused: bool

proc useForeign(f: ptr Foreign) {.thread.} =
  try:
    discard f.ctx[].findCrs("utm")
  except ProjThreadError:
    f.refused = true

proc at(lon, lat: float): Option[Coord] =
  some(Coord(x: lon, y: lat))

proc ids(list: seq[CrsInfo]): seq[string] =
  list.mapIt(it.id)

suite "findCrs":
  let ctx = newProjContext()

  test "all the words, in any order and case":
    var byHand: seq[string]
    for info in ctx.crsCatalog():
      let name = info.name.toLowerAscii
      if "utm" in name and "zone" in name and "14n" in name:
        byHand.add info.id
    check byHand.len > 1
    check ctx.findCrs("UTM zone 14N").ids == byHand
    check ctx.findCrs("zone 14n utm").ids == byHand
    check ctx.findCrs("  Zone\t14N   UTM ").ids == byHand
    check ctx.findCrs("utm nosuchword").len == 0

  test "a name equal to the words comes first":
    check ctx.findCrs("WGS 84")[0].id == "EPSG:4326"
    check ctx.findCrs(" wgs 84 ")[0].id == "EPSG:4326"
    check ctx.findCrs("WGS  84")[0].id == "EPSG:4326"
    # EPSG:11047's name ends with a blank in the database
    check ctx.findCrs("ETRS89-ALB [2008]")[0].id == "EPSG:11047"
    # the rest keep the catalogue's order
    var others: seq[string]
    for info in ctx.crsCatalog():
      let name = info.name.toLowerAscii
      if "wgs" in name and "84" in name and name != "wgs 84":
        others.add info.id
    check ctx.findCrs("WGS 84").ids == @["EPSG:4326"] & others

  test "words and a place":
    check "EPSG:2277" in ctx.findCrs("texas central", at(-99.5, 30.5)).ids
    check "EPSG:2277" notin ctx.findCrs("texas central", at(10, 50)).ids
    check "EPSG:2277" notin ctx.findCrs("utm", at(-99.5, 30.5)).ids

  test "a place alone, its z and t not read":
    let here = ctx.findCrs(place = at(-99.5, 30.5))
    check "EPSG:2277" in here.ids
    check here.len < ctx.crsCatalog().len
    let other = some(Coord(x: -99.5, y: 30.5, z: NaN, t: NaN))
    check ctx.findCrs(place = other).ids == here.ids

  test "the edges of an area are inside":
    var area: LonLatBox
    for info in ctx.crsCatalog():
      if info.id == "EPSG:2277":
        area = info.area.get
    for (lon, lat) in [
      (area.west, area.south),
      (area.east, area.north),
      (area.west, area.north),
      (area.east, area.south),
    ]:
      check "EPSG:2277" in ctx.findCrs(place = at(lon, lat)).ids

  test "an edge given as 0..360 is still the edge":
    # EPSG:2000, Anguilla: its west edge is -63.22, so 296.78 is the same place.
    var area: LonLatBox
    for info in ctx.crsCatalog():
      if info.id == "EPSG:2000":
        area = info.area.get
    check "EPSG:2000" in ctx.findCrs(place = at(area.west + 360, area.south)).ids
    # The tolerance is 1e-9 degrees: 1e-6 beyond the edge is outside, also at 0..360.
    check "EPSG:2000" notin ctx.findCrs(place = at(area.west - 1e-6, area.south)).ids
    check "EPSG:2000" notin
      ctx.findCrs(place = at(area.west - 1e-6 + 360, area.south)).ids

  test "an area across the antimeridian":
    # EPSG:3338, NAD83 / Alaska Albers: from 172.42 east to -129.99.
    for lon in [175.0, -150.0, 180.0, -180.0, 535.0]:
      check "EPSG:3338" in ctx.findCrs("alaska albers", at(lon, 55)).ids
    check "EPSG:3338" notin ctx.findCrs("alaska albers", at(0, 55)).ids
    check ctx.findCrs(place = at(181, 55)).ids == ctx.findCrs(place = at(-179, 55)).ids
    check "EPSG:3338" in ctx.findCrs(place = at(181, 55)).ids

  test "180 and -180 are one meridian":
    # EPSG:3832's area ends on one side of it only.
    let east = ctx.findCrs(place = at(180, 0))
    check east.len > 0
    check east.ids == ctx.findCrs(place = at(-180, 0)).ids

  test "the edge tolerance holds across the antimeridian":
    # EPSG:32660 (UTM 60N) ends at 180; EPSG:32601 (UTM 1N) starts at -180.
    check "EPSG:32660" in ctx.findCrs(place = at(180.0000000001, 1)).ids
    check "EPSG:32601" in ctx.findCrs(place = at(179.9999999999, 1)).ids
    check "EPSG:32660" notin ctx.findCrs(place = at(180.000001, 1)).ids
    check "EPSG:32601" notin ctx.findCrs(place = at(179.999999, 1)).ids

  test "a CRS without an area is not listed for a place":
    # EPSG:4296, Sudan: deprecated, and the database states no area.
    check "EPSG:4296" in ctx.findCrs("sudan", deprecated = true).ids
    check "EPSG:4296" notin ctx.findCrs("sudan", at(30, 15), deprecated = true).ids

  test "deprecated, kinds and authority":
    check "EPSG:4296" notin ctx.findCrs("sudan").ids
    check ctx.findCrs("sudan", deprecated = true).anyIt(it.deprecated)
    check "EPSG:4979" notin ctx.findCrs("WGS 84").ids
    check ctx.findCrs("WGS 84", kinds = {ckGeographic3D})[0].id == "EPSG:4979"
    check "EPSG:4978" in ctx.findCrs("WGS 84", kinds = {}).ids
    check ctx.findCrs("WGS 84", authority = "OGC")[0].authority == "OGC"
    check ctx.findCrs("WGS 84", authority = "NOSUCH").len == 0

  test "nothing to search by":
    for words in ["", " \t\n "]:
      expect ValueError:
        discard ctx.findCrs(words)

  test "no longitude and latitude":
    for (lon, lat) in [
      (NaN, 0.0),
      (Inf, 0.0),
      (-Inf, 0.0),
      (0.0, NaN),
      (0.0, Inf),
      (0.0, -Inf),
      (0.0, 90.001),
      (0.0, -90.001),
    ]:
      expect ValueError:
        discard ctx.findCrs("utm", at(lon, lat))
    check ctx.findCrs(place = at(0, 90)).len > 0
    check ctx.findCrs(place = at(0, -90)).len > 0

  test "a context of another thread is refused":
    var f = Foreign(ctx: addr ctx)
    var t: Thread[ptr Foreign]
    createThread(t, useForeign, addr f)
    joinThread(t)
    check f.refused
