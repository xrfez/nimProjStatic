## Separate binary: re-executes itself to check stderr.
## A grid file that is empty, not a TIFF or cut short is refused where it is
## opened: for PROJ and for every report it is missing, and its `GridUse` says
## `damaged` with the path. Damage the check cannot see is left to PROJ, which
## prints nothing; the error of the failed point names the grid files read.
##
## Seen to fail, one guard removed at a time. In private/gridcheck: the empty
## file, the read past the end (RangeDefect), either byte order mark, the
## version, BigTIFF's offset size, the value and the strip beyond the end
## (offset and length each), the type's length (division by zero,
## IndexDefect), the value kept in its entry, the name's case and .tiff;
## without the limit on reading, directories that point back never ended; the
## directories below another one, their offset's type, their depth. In
## private/core: the refusal (each kind of damage gave other results than a
## missing file), the file remembered once, the record emptied with PROJ's
## cache, the whole name, a grid's full path, its place in a folder, the
## separators a folder's name ends with. In transform: `damaged` only when not available, the @ of an optional grid
## (looked up in PROJ's database, and in the folders), the hint without absent
## files, the grids named in the creation error (every copy, each once, nothing
## when none, at most five missing). Either libtiff handler call removed
## printed read errors or a StripByteCounts warning.
##
## With `readAll` in place of `drain`, `parts` read short on both streams under
## Wine. With stderr read after stdout, `full-pipe` timed out on Linux and
## under Wine.

import std/[assertions, options, os, osproc, random, streams, strutils, tempfiles]
import nimProjStatic
import nimProjStatic/private/[core, gridcheck]
import fixtures

const
  conus = "us_noaa_conus.tif"
  egm = "us_nga_egm96_15.tif"
  texas = LonLatBox(west: -100, south: 29, east: -97, north: 32)

# ------------------------------------------------------- the check alone --

type Entry = tuple[tag, kind, count, value: int] # -1: all bits set

func num(v: uint64, width: int, bigEndian: bool): string =
  result = ""
  for i in 0 ..< width:
    let shift = 8 * (if bigEndian: width - 1 - i else: i)
    result.add char((v shr shift) and 0xFF)

func tiff(
    entries: openArray[Entry],
    size: int,
    big, bigEndian: bool,
    next = 0,
    first = 0,
    offsetSize = 8,
): string =
  # A TIFF of `size` bytes: the header, at `first` (right after the header
  # when 0) one directory of `entries` that names `next` as the following
  # one, and zeros.
  let w = if big: 8 else: 4
  result = if bigEndian: "MM" else: "II"
  result.add num(if big: 43 else: 42, 2, bigEndian)
  if big:
    result.add num(uint64(offsetSize), 2, bigEndian) & num(0, 2, bigEndian)
  let at =
    if first == 0:
      result.len + w
    else:
      first
  result.add num(cast[uint64](at), w, bigEndian)
  if at == result.len:
    result.add num(uint64(entries.len), if big: 8 else: 2, bigEndian)
    for e in entries:
      result.add num(uint64(e.tag), 2, bigEndian) & num(uint64(e.kind), 2, bigEndian)
      result.add num(cast[uint64](e.count), w, bigEndian)
      result.add num(cast[uint64](e.value), w, bigEndian)
    result.add num(cast[uint64](next), w, bigEndian)
  if size > result.len:
    result.add repeat('\0', size - result.len)
  else:
    result.setLen size

proc accepts(dir, content: string, name = "x.tif"): bool =
  let path = dir / "checked"
  writeFile(path, content)
  var f: File
  doAssert open(f, path, fmRead)
  result = looksWhole(f, content.len, name)
  close(f)

proc changed(dir, content: string, times, span: int, r: var Rand): array[bool, int] =
  # `times` changes of one byte among the first `span`, each checked and
  # undone: how many were refused and how many accepted.
  result = [0, 0]
  let path = dir / "changed"
  writeFile(path, content)
  var f: File
  doAssert open(f, path, fmReadWriteExisting)
  for _ in 0 ..< times:
    let at = r.rand(min(span, content.len) - 1)
    var b = content[at]
    while b == content[at]:
      b = [char(0), char(1), char(0x80), char(0xFF), char(r.rand(255))][r.rand(4)]
    f.setFilePos(at)
    f.write(b)
    f.flushFile()
    inc result[looksWhole(f, content.len, "x.tif")]
    f.setFilePos(at)
    f.write(content[at])
  close(f)

proc checkAlone(tmp: string) =
  const far = -1 # every bit set
  for big in [false, true]:
    for be in [false, true]:
      let long = if big: 16 else: 4 # LONG8 or LONG: fills an entry's value
      let dirAt = if big: 16 else: 8
      let w = if big: 8 else: 4
      template t(entries: openArray[Entry], size = 256, next = 0): string =
        tiff(entries, size, big, be, next)

      # One strip, or tile, of 56 bytes at 200 in a file of 256.
      for tags in [(273, 279), (324, 325)]:
        let (offsets, counts) = tags
        doAssert accepts(tmp, t([(offsets, long, 1, 200), (counts, long, 1, 56)]))
        doAssert not accepts(tmp, t([(offsets, long, 1, 200), (counts, long, 1, 57)]))
        doAssert not accepts(tmp, t([(offsets, long, 1, 300), (counts, long, 1, 0)]))
        doAssert not accepts(tmp, t([(offsets, long, 1, far), (counts, long, 1, 2)]))
      # 600 strips, their offsets and byte counts (SHORT) kept outside the
      # directory: the last one is compared too.
      var many = t([(273, long, 600, 1000), (279, 3, 600, 6000)], 8000)
      for i in 0 ..< 600:
        many[1000 + i * w ..< 1000 + (i + 1) * w] = num(7200, w, be)
        many[6000 + i * 2 ..< 6002 + i * 2] = num(800, 2, be)
      doAssert accepts(tmp, many)
      many[6000 + 599 * 2 ..< 6002 + 599 * 2] = num(801, 2, be)
      doAssert not accepts(tmp, many)
      # A value kept outside the directory: 56 bytes of text at 200.
      doAssert accepts(tmp, t([(270, 2, 56, 200)]))
      doAssert not accepts(tmp, t([(270, 2, 57, 200)]))
      doAssert not accepts(tmp, t([(270, 2, 9, 300)]))
      doAssert not accepts(tmp, t([(270, 2, 9, far)]))
      doAssert not accepts(tmp, t([(270, 12, 8, 200)])) # 8 doubles
      # Kept in the entry itself: the value is no offset.
      doAssert accepts(tmp, t([(270, 2, w, far)]))
      # A type it does not know has no length to judge.
      for kind in [0, 14, 19, 99, 65535]:
        doAssert accepts(tmp, t([(270, kind, far, far)]))
      # The directory itself: where it starts, its entries, the next one.
      doAssert not accepts(tmp, tiff([], 256, big, be, first = 255))
      doAssert not accepts(tmp, tiff([], 256, big, be, first = 256))
      doAssert not accepts(tmp, tiff([], 256, big, be, first = far))
      let dirEnd = dirAt + (if big: 8 else: 2) + (if big: 20 else: 12) + w
      doAssert accepts(tmp, t([(270, 2, 1, 0)], dirEnd))
      doAssert not accepts(tmp, t([(270, 2, 1, 0)], dirEnd - 1)) # no next one
      doAssert not accepts(tmp, t([(270, 2, 1, 0)], dirEnd - w - 1)) # a cut entry
      doAssert not accepts(tmp, t([], next = 300))
      doAssert not accepts(tmp, t([], next = far))
      # Directories that point back end, and what lies inside is accepted.
      doAssert accepts(tmp, t([], 65536, next = dirAt))
      # Directories below this one (SubIFDs): each is checked like the others.
      let ifd = if big: 18 else: 13 # IFD8 or IFD
      for kind in [ifd, long]:
        doAssert accepts(tmp, t([(330, kind, 1, 200)])) # no entries there
        for outside in [255, 300, far]:
          doAssert not accepts(tmp, t([(330, kind, 1, outside)]))
      doAssert accepts(tmp, t([(330, 2, 1, far)])) # text: no offset
      template dirOf(entry: Entry, after = 0): string =
        t([entry], next = after).substr(dirAt, dirEnd - 1)

      for (second, content, whole) in [
        (400, dirOf((270, 2, 56, 456)), true),
        (400, dirOf((270, 2, 57, 456)), false), # a value beyond the end
        (400, dirOf((270, 2, 1, 0), after = 480), true),
        (400, dirOf((270, 2, 1, 0), after = 600), false), # the one after it
        (400, dirOf((330, ifd, 1, 480)), true),
        (400, dirOf((330, ifd, 1, 600)), false), # one below it
        (512, dirOf((270, 2, 1, 0)), false),
      ]:
        # Two of them, so their offsets are kept outside the entry.
        var two = t([(330, ifd, 2, 200)], 512)
        two[200 ..< 200 + 2 * w] = num(300, w, be) & num(uint64(second), w, be)
        two[400 ..< 400 + content.len] = content
        doAssert accepts(tmp, two) == whole, $second & " " & $whole
      # Directories below that name the first one again end too.
      doAssert accepts(tmp, t([(330, ifd, 1, dirAt)], 1 shl 20))
      var round = t([(330, ifd, 1000, 200)], 65536)
      for i in 0 ..< 1000:
        round[200 + i * w ..< 200 + (i + 1) * w] = num(uint64(dirAt), w, be)
      doAssert accepts(tmp, round)
      # The name decides: only a .tif or .tiff is read as one.
      let cut = t([(273, long, 1, 200), (279, long, 1, 57)])
      doAssert not accepts(tmp, cut, "dir/X.TIF")
      doAssert not accepts(tmp, cut, "x.tiff")
      doAssert accepts(tmp, cut, "x.gsb")
      doAssert accepts(tmp, cut, "x.tif.gtx")
  # Numbers whose product would pass the end of 64 bits.
  let wrap = (1 shl 61) + 1 # times 8 bytes: 8
  doAssert not accepts(tmp, tiff([(270, 16, wrap, 16)], 256, true, false))
  doAssert not accepts(
    tmp,
    "II" & num(43, 2, false) & num(8, 4, false) & num(16, 8, false) &
      num(high(uint64), 8, false) & repeat('\0', 232),
  ) # entries
  # What does not begin as a TIFF, under a .tif name.
  let good = tiff([], 256, false, false)
  doAssert accepts(tmp, good)
  for head in ["XX*\0", "IM*\0", "MI\0*", "II)\0", "II,\0", "\0\0\0\0"]:
    doAssert not accepts(tmp, head & good.substr(4)), head
  doAssert not accepts(tmp, tiff([], 256, true, false, offsetSize = 4))
  doAssert not accepts(tmp, good.substr(0, 6))
  doAssert not accepts(tmp, "II*")
  let page = "<html><body><h1>404 Not Found</h1></body></html>\n"
  doAssert not accepts(tmp, page)
  # Another format: only an empty file is refused.
  for name in ["x.tif", "x.gsb", "x.gtx", "x.json", "x"]:
    doAssert not accepts(tmp, "", name), name
  for name in ["x.gsb", "x.gtx", "x.json", "x"]:
    doAssert accepts(tmp, page, name), name

  # A real grid: whole it passes, and no beginning of it does.
  let grid = readFile(gridDir / conus)
  doAssert accepts(tmp, grid)
  for i in 0 ..< 200:
    let n = i * grid.len div 200
    doAssert not accepts(tmp, grid.substr(0, n - 1)), $n & " bytes accepted"
  doAssert not accepts(tmp, grid.substr(0, grid.len - 2))
  # PROJ's own test grids (BigTIFF, big-endian, tiles, sub-grids, overviews).
  let buildRootOverride = getEnv("NIMPROJSTATIC_BUILD_ROOT")
  let buildRoot =
    if buildRootOverride.len > 0:
      buildRootOverride
    else:
      testsDir.parentDir / "build"
  let projTests = buildRoot / "src" / "proj-9.9.1" / "data" / "tests"
  var intact = 0
  for path in walkFiles(projTests / "*.tif"):
    let content = readFile(path)
    if "truncated" in path.extractFilename:
      doAssert not accepts(tmp, content), path
    else:
      doAssert accepts(tmp, content), path
      inc intact
  if intact == 0:
    echo "  [skipped] PROJ's test grids: none in ", projTests
  else:
    echo "  [OK] ", intact, " intact test grids of PROJ accepted"

  # 10,000 changes of one byte: no Defect, no hang, and both answers occur.
  var r = initRand(20261224)
  var answers = changed(tmp, grid, 4000, 2048, r)
  for accepted, n in changed(tmp, grid, 2000, grid.len, r):
    answers[accepted] += n
  for big in [false, true]:
    for be in [false, true]:
      let long = if big: 16 else: 4
      let small = tiff(
        [(273, long, 3, 300), (279, long, 3, 340), (270, 2, 20, 400), (324, 3, 1, 0)],
        512,
        big,
        be,
        next = 200,
      )
      for accepted, n in changed(tmp, small, 1000, 300, r):
        answers[accepted] += n
  doAssert answers[false] + answers[true] == 10_000
  doAssert answers[false] > 100 and answers[true] > 100, $answers

# ------------------------------------------- refused: the file is missing --

func names(ops: openArray[Operation]): string =
  result = ""
  for op in ops:
    result.add op.name & (if op.available: "" else: " (cannot run)") & "; "

func gridNames(grids: openArray[GridUse]): string =
  result = ""
  for g in grids:
    doAssert not (g.available and g.damaged)
    result.add g.name & (if g.available: " " else: " (missing) ")

proc attempt(t: Transformer, p: Coord, backwards: bool): string =
  try:
    let q =
      if backwards:
        t.inverse(p)
      else:
        t.transform(p)
    result = formatFloat(q.x, ffDecimal, 9) & " " & formatFloat(q.y, ffDecimal, 9)
    result.add " by " & t.lastUsedOperation.get.name
  except ProjTransformError as e:
    result = "error " & $e.code & ": " & e.msg
  result.add " " & $t.lastOutcome

proc seen(ctx: ProjContext): seq[string] =
  # What a user sees of NAD27 to NAD83 with this context: per kind of options
  # the points, the arrays and every report, the grid files by name.
  result = @[]
  for kind in ["default", "onlyBest", "no ballpark", "area"]:
    let t = ctx.newTransformer(
      "EPSG:4267",
      "EPSG:4269",
      area =
        if kind == "area":
          some(texas)
        else:
          none(LonLatBox),
      allowBallpark = kind != "no ballpark",
      onlyBest = kind == "onlyBest",
    )
    let points = [Coord(x: -98, y: 30), Coord(x: -120, y: 45), Coord(x: 10, y: 50)]
    for backwards in [false, true]:
      for p in points:
        result.add kind & " point: " & attempt(t, p, backwards)
        result.add kind & " at: " & names(t.betterAt(p))
      var x = [-98.0, -120.0, 10.0]
      var y = [30.0, 45.0, 50.0]
      let outcome =
        if backwards:
          t.inverse(x, y)
        else:
          t.transform(x, y)
      result.add kind & " arrays: " & $x & $y & " " & $outcome
    result.add kind & " candidates: " & names(t.candidates)
    for op in t.candidates:
      result.add kind & " grids of " & op.name & ": " & gridNames(op.grids)
    result.add kind & " anywhere: " & names(t.betterAnywhere) & $t.isBestAnywhere
    result.add kind & " in: " & names(t.betterIn(texas))
    result.add kind & " missing: " & gridNames(t.missingGridsAnywhere) & "| " &
      gridNames(t.betterIn(texas).missingGrids)

proc conusOf(ctx: ProjContext): GridUse =
  # The grid's record in a report of a transformer of this context.
  let t = ctx.newTransformer("EPSG:4267", "EPSG:4269")
  result = GridUse()
  for op in t.candidates:
    for g in op.grids:
      if g.name == conus:
        result = g

proc checkRefused(tmp: string) =
  let grid = readFile(gridDir / conus)
  createDir(tmp / "none")
  let missing = seen(newProjContext([tmp / "none"]))
  doAssert missing != seen(newProjContext([gridDir])) # the grid matters
  let absent = conusOf(newProjContext([tmp / "none"]))
  doAssert absent.name == conus and not absent.available and not absent.damaged
  doAssert absent.path == ""
  let kinds = {
    "0 bytes": "",
    "8 bytes": grid.substr(0, 7),
    "a cut directory": grid.substr(0, 99),
    "a page": "<html><body><h1>404 Not Found</h1></body></html>\n",
    "half": grid.substr(0, grid.len div 2 - 1),
    "one byte short": grid.substr(0, grid.len - 2),
  }
  for (kind, content) in kinds:
    let dir = tmp / kind
    createDir(dir)
    writeFile(dir / conus, content)
    let got = seen(newProjContext([dir]))
    doAssert got.len == missing.len
    for i, line in got:
      doAssert line == missing[i], kind & ":\n" & line & "\nmissing:\n" & missing[i]
    let g = conusOf(newProjContext([dir]))
    doAssert g.damaged and not g.available, kind
    doAssert g.path == dir / conus, kind & ": " & g.path
    doAssert g.url == absent.url and g.packageName == absent.packageName
    # The folder named with separators at its end: the same file, also when it
    # is named both ways.
    for ending in ["/", "//"]:
      for dirs in [@[dir & ending], @[dir & ending, dir]]:
        let ctx = newProjContext(dirs)
        let named = conusOf(ctx)
        doAssert named.damaged and not named.available, kind & ": " & $dirs
        doAssert named.path == dir / conus, kind & ": " & named.path
        doAssert ctx.state.damagedFiles == @[dir / conus], $ctx.state.damagedFiles
    # A good copy in a later folder is used, and nothing is damaged then.
    let both = newProjContext([dir, gridDir])
    doAssert seen(both) == seen(newProjContext([gridDir])), kind
    let used = conusOf(both)
    doAssert used.available and not used.damaged, kind
    doAssert used.path == gridDir / conus, kind & ": " & used.path

proc checkLater(tmp: string) =
  # A grid folder added later: PROJ asks for every grid again, and what was
  # refused before is judged again.
  let dir = tmp / "first"
  createDir(dir)
  createDir(tmp / "empty")
  writeFile(dir / conus, "<html></html>")
  var ctx = newProjContext([dir])
  doAssert conusOf(ctx).damaged
  doAssert ctx.state.damagedPath(conus) == dir / conus
  doAssert ctx.state.damagedPath("noaa_conus.tif") == "" # the whole name only
  doAssert ctx.state.damagedPath(dir / conus) == dir / conus
  doAssert ctx.state.damagedPath("/elsewhere" / conus) == ""
  removeFile(dir / conus)
  doAssert conusOf(ctx).damaged # PROJ remembers what it found
  ctx.addGridDirectory(tmp / "empty")
  let gone = conusOf(ctx)
  doAssert not gone.damaged and not gone.available and gone.path == ""
  writeFile(dir / conus, "")
  ctx.addGridDirectory(gridDir)
  let used = conusOf(ctx)
  doAssert used.available and not used.damaged and used.path == gridDir / conus
  doAssert ctx.state.damagedPath(conus) == dir / conus
  # A file asked for again and again is remembered once.
  for _ in 1 .. 3:
    doAssertRaises ProjDefinitionError:
      discard ctx.newCrs("+proj=hgridshift +grids=" & conus & " +type=crs")
  doAssert ctx.state.damagedFiles == @[dir / conus]

proc checkNamed(tmp: string) =
  # A grid named in a PROJ string, or in the WKT of its CRS: each way to name it
  # gives the same record in every report, also in a fresh context.
  let (first, second) = (tmp / "first", tmp / "second")
  for dir in [first, second, first / "sub", second / "sub", first / "dir"]:
    createDir(dir)
  let content = readFile(gridDir / conus)
  const
    own = "mine.tif" # not in PROJ's database
    nad = "+proj=longlat +ellps=clrk66 +nadgrids="
    geoid = "+proj=longlat +datum=WGS84 +vunits=m +geoidgrids="

  proc put(dir, file: string, good: bool) =
    for path in [dir / file, dir / "sub" / file]:
      writeFile(
        path,
        if good:
          content
        else:
          content.substr(0, 999),
      )

  proc check(
      ctx: ProjContext, crs: Crs, to, name, path: string, damaged, shifts: bool
  ) =
    # `name` in the reports of crs -> to: the file at `path` ("": missing).
    let optional = name.startsWith('@')
    let t = newTransformer(crs, ctx.newCrs(to))
    let what = name & " at " & path
    let op = t.candidates[0]
    var g = GridUse()
    for grid in op.grids:
      if grid.name == name:
        g = grid
    let found = path.len > 0 and not damaged
    doAssert g.name == name and g.path == path, what & ": " & $g
    doAssert g.damaged == damaged and g.available == found, what & ": " & $g
    if name in [conus, "@" & conus]:
      doAssert g.url.endsWith("/" & conus), what
    doAssert (g in t.candidates.missingGrids) == not found, what
    # PROJ runs an operation without a grid that may be absent.
    doAssert op.available == (found or optional), what
    let place = Coord(x: -98, y: 30)
    let listed = g in t.betterAt(place).missingGrids
    doAssert listed == not (found or optional), what
    if shifts:
      if op.available:
        doAssert (t.transform(place).x != place.x) == found, what
      if found:
        try:
          discard t.transform(Coord(x: 10, y: 50))
          doAssert false, "a point outside the grid"
        except ProjTransformError as e:
          doAssert name in e.msg.substr(e.msg.find(" (grid files: ")), e.msg
    if not op.available:
      try:
        discard newTransformer(crs, ctx.newCrs(to), onlyBest = true)
        doAssert false, "made without its grid"
      except ProjOperationError as e:
        let why =
          if damaged:
            "damaged grid files: " & path
          else:
            "missing grid files: "
        doAssert why in e.msg, e.msg

  when defined(posix):
    createSymlink(first, tmp / "other") # as long as "first"
  for file in [conus, own]:
    when defined(posix):
      createSymlink(first / file, tmp / "first-" & file)
      for dir in [first, second]:
        createSymlink(dir / file, dir / "link-" & file)
      createSymlink(first, tmp / "to-first-" & file)
    # (The two names differ only in how the @ is resolved: one state for one.)
    for (inFirst, inSecond) in [(false, true), (false, false), (true, true)][
        0 .. (if file == conus: 2 else: 0)
    ]:
      first.put(file, inFirst)
      second.put(file, inSecond)
      let used = if inFirst or not inSecond: first else: second
      var ways = @[
        # The name, the file it stands for, whether that one is damaged.
        (file, used / file, not (inFirst or inSecond)),
        # PROJ keeps a name as it is written: its "/" stays on Windows too.
        ("sub/" & file, used & DirSep & "sub/" & file, not (inFirst or inSecond)),
        (first / file, first / file, not inFirst),
        (second / file, second / file, not inSecond),
        ("./" & file, "", false),
        ("../first/" & file, "", false),
        (second & "/../first/" & file, "", false),
        (tmp / file, "", false),
        ("no-" & file, "", false),
      ]
      when defined(posix):
        ways.add ("link-" & file, used / "link-" & file, not (inFirst or inSecond))
        ways.add (first / "link-" & file, first / "link-" & file, not inFirst)
        # Links into a folder searched, from paths beside it.
        ways.add (tmp / "to-first-" & file / file, "", false)
        ways.add (tmp / "other" / file, "", false)
        ways.add (tmp / "first-" & file, "", false)
      for (name, path, damaged) in ways:
        for asked in [name, "@" & name]:
          let ctx = newProjContext([first, second]) # nothing opened before
          for (crs, to) in {
            nad & asked: "EPSG:4326",
            nad & "@absent.tif," & asked: "EPSG:4326",
            geoid & asked: "EPSG:4979",
          }:
            let text = crs & " +type=crs"
            var forms = @[text]
            if "absent" notin crs:
              forms.add ctx.newCrs(text).toWkt
            for form in forms:
              ctx.check(ctx.newCrs(form), to, asked, path, damaged, to == "EPSG:4326")
  # A name that ends like a damaged file's path is another file.
  removeFile(first / conus)
  removeFile(second / conus)
  first.put(own, false)
  writeFile(first / "sub" / conus, "")
  let ctx = newProjContext([first])
  let t = ctx.newTransformer(
    "+proj=longlat +ellps=clrk66 +nadgrids=" & first / "sub" / conus & "," & conus &
      " +type=crs",
    "EPSG:4326",
  )
  for g in t.candidates[0].grids:
    doAssert g.damaged == (g.name != conus) and not g.available, $g
  # The "null" grid of PROJ is no file, and is always there.
  let null = ctx.newTransformer(
    "+proj=longlat +ellps=clrk66 +nadgrids=@" & own & ",@null +type=crs", "EPSG:4326"
  )
  for g in null.candidates[0].grids:
    doAssert g.available == (g.name == "@null") and g.damaged == (g.name == "@" & own)

proc checkCreation(tmp: string) =
  # A transformer that cannot be made for want of a grid names it.
  let what =
    "no operation from WGS 84 + EGM96 height (EPSG:9707) to WGS 84 (EPSG:4979): "
  let fixtures = testsDir / "data" / "damaged-grids"
  createDir(tmp / "none")
  for dir in [tmp / "none", fixtures, fixtures / "single-strip"]:
    let why =
      if dir == tmp / "none":
        "missing grid files: " & egm
      else:
        "damaged grid files: " & dir / egm
    for (given, best) in [(dir, false), (dir, true), (dir & "/", false)]:
      let ctx = newProjContext([given])
      try:
        discard ctx.newTransformer(
          "EPSG:9707", "EPSG:4979", allowBallpark = false, onlyBest = best
        )
        doAssert false, "made without its grid"
      except ProjOperationError as e:
        doAssert e.msg.startsWith(what) and e.msg.endsWith(" (" & why & ")"), e.msg
      # With a ballpark allowed it is made, and the reports name the grid.
      let t = ctx.newTransformer("EPSG:9707", "EPSG:4979", onlyBest = best)
      let grids = t.missingGridsAnywhere
      doAssert grids.len == 1 and grids[0].name == egm
      doAssert grids[0].damaged == (dir != tmp / "none")
  # Every damaged copy, in search order, each once.
  try:
    discard newProjContext([fixtures / "single-strip", fixtures, fixtures])
      .newTransformer("EPSG:9707", "EPSG:4979", allowBallpark = false)
    doAssert false, "made without its grid"
  except ProjOperationError as e:
    let copies = fixtures / "single-strip" / egm & ", " & fixtures / egm
    doAssert e.msg.endsWith(" (damaged grid files: " & copies & ")"), e.msg
  # Both kinds in one error, each file once.
  try:
    discard newProjContext([fixtures]).newTransformer(
        "EPSG:4267+5773", "EPSG:4979", area = some(texas), allowBallpark = false
      )
    doAssert false, "made without a grid"
  except ProjOperationError as e:
    doAssert e.msg.endsWith("; damaged grid files: " & fixtures / egm & ")"), e.msg
    doAssert e.msg.count(conus) == 1 and " (missing grid files: " in e.msg, e.msg
  # Many missing: the first five in the order of the operations and how many
  # more. Damaged ones are all named, and are not among the missing.
  let (nad83, navd88) = ("EPSG:6319", "EPSG:6318+5703")
  let lacking =
    newProjContext([tmp / "none"]).newTransformer(nad83, navd88).missingGridsAnywhere
  doAssert lacking.len >= 14, $lacking.len
  let many = tmp / "many"
  createDir(many)
  for hurt in [0, 7, lacking.len - 6, lacking.len - 5]:
    # The last `hurt` grids are there, empty.
    var missing, damaged: seq[string] = @[]
    for i, g in lacking:
      if i < lacking.len - hurt:
        missing.add g.name
      else:
        writeFile(many / g.name, "")
        damaged.add many / g.name
    var why = " (missing grid files: " & missing[0 ..< 5].join(", ")
    if missing.len > 5:
      why.add " and " & $(missing.len - 5) & " more"
    if damaged.len > 0:
      why.add "; damaged grid files: " & damaged.join(", ")
    try:
      discard
        newProjContext([many]).newTransformer(nad83, navd88, allowBallpark = false)
      doAssert false, "made without a grid"
    except ProjOperationError as e:
      doAssert e.msg.endsWith(": PROJ gave no reason" & why & ")"),
        e.msg & "\nnot" & why
  # No grid is at fault: nothing is added.
  try:
    discard
      newProjContext().newTransformer("EPSG:4326", "EPSG:4047", allowBallpark = false)
    doAssert false, "made without a ballpark"
  except ProjOperationError as e:
    doAssert e.msg.endsWith("(EPSG:4047): PROJ gave no reason"), e.msg

# ---------------------------------------------- damage the check cannot see --

proc checkPoint(t: Transformer, p: Coord, reason: string, backwards = false) =
  try:
    discard (if backwards: t.inverse(p) else: t.transform(p))
    doAssert false, "expected a failed point"
  except ProjTransformError as e:
    let direction = if backwards: " backwards" else: ""
    doAssert e.msg.endsWith(")" & direction & ": " & reason), e.msg
  doAssert t.lastOutcome.failed == 1
  doAssert t.lastUsedOperation.isNone

proc checkUnseen(tmp: string) =
  # The right length with wrong bytes inside: PROJ opens it, a point fails,
  # libtiff's words are not printed and the error names the file.
  var grid = readFile(gridDir / conus)
  for i in grid.len div 2 ..< grid.len:
    grid[i] = '\0'
  writeFile(tmp / conus, grid)
  let ctx = newProjContext([tmp])
  doAssert conusOf(ctx).available
  let t = ctx.newTransformer(
    "EPSG:4267", "EPSG:4269", area = some(texas), allowBallpark = false
  )
  let hint = " (grid files: " & conus & ")"
  for backwards in [false, true]:
    checkPoint(
      t,
      Coord(x: -98, y: 30),
      "Coordinate to transform falls outside grid" & hint,
      backwards,
    )
    var x = [-98.0, -98.5]
    var y = [30.0, 30.5]
    let outcome =
      if backwards:
        t.inverse(x, y)
      else:
        t.transform(x, y)
    doAssert outcome.failed == x.len
  # A vertical grid of the right length whose only strip cannot be decoded:
  # PROJ's truncated fixture filled up with zeros and marked as deflate.
  var strip = readFile(testsDir / "data" / "damaged-grids" / "single-strip" / egm)
  strip.add repeat('\0', 4_152_960)
  strip[54] = char(8) # Compression
  writeFile(tmp / egm, strip)
  let v = ctx.newTransformer("EPSG:9707", "EPSG:4979", allowBallpark = false)
  let damage = " (grid files: " & egm & "). A damaged file can cause this error."
  for backwards in [false, true]:
    checkPoint(v, Coord(z: 100), "PROJ gave no reason" & damage, backwards)
    var x, y: array[2, float]
    var z = [100.0, 100.0]
    let outcome =
      if backwards:
        v.inverse(x, y, z)
      else:
        v.transform(x, y, z)
    doAssert outcome.failed == x.len
  # The same strip, readable, with a byte count of 0: libtiff warns and works
  # the count out; the geoid of zeros is used and nothing is printed.
  strip[54] = char(1)
  strip[114 .. 117] = "\0\0\0\0" # StripByteCounts
  createDir(tmp / "warned")
  writeFile(tmp / "warned" / egm, strip)
  let w = newProjContext([tmp / "warned"]).newTransformer(
      "EPSG:9707", "EPSG:4979", allowBallpark = false
    )
  doAssert w.transform(Coord(z: 100)).z == 100.0

proc checkOther() =
  let ctx = newProjContext([gridDir])
  let utm = ctx.newTransformer("EPSG:4326", "EPSG:32614")
  checkPoint(utm, Coord(y: 100), "utm: Invalid latitude")
  for best in [false, true]:
    let t = ctx.newTransformer(
      "EPSG:4267",
      "EPSG:4269",
      area = some(texas),
      allowBallpark = false,
      onlyBest = best,
    )
    if best:
      checkPoint(t, Coord(), "No operation matching criteria found for coordinate")
    else:
      checkPoint(
        t,
        Coord(),
        "Coordinate to transform falls outside grid (grid files: us_noaa_conus.tif)",
      )

  # Only files that are there: a grid that may be absent and is, is not named.
  let optional = ctx.newTransformer(
    "+proj=longlat +ellps=clrk66 +nadgrids=@absent.tif," & conus & " +type=crs",
    "EPSG:4326",
  )
  doAssert optional.candidates[0].grids.len == 2
  checkPoint(
    optional,
    Coord(x: 10, y: 50),
    "Coordinate to transform falls outside grid (grid files: us_noaa_conus.tif)",
  )

# -------------------------------------------- the reading of a child's words --

const firstPart = "first part, "

proc restPart(mode: string): string =
  if mode == "full-pipe":
    result = repeat('x', 1 shl 20) # more than a pipe holds
  else:
    result = "second part"

proc writeParts(mode: string) =
  # Each stream in two writes with a pause between, all of stderr first.
  let rest = restPart(mode)
  for f in [stderr, stdout]:
    f.write firstPart
    f.flushFile()
    sleep(200)
    # Avoid emitting a large stderr payload byte by byte on Windows.
    discard f.writeBuffer(rest.cstring, rest.len)
    f.flushFile()

proc drain(job: ptr tuple[stream: Stream, text: string]) {.thread.} =
  # A Windows pipe can return a short read while its writer is still running.
  # Read until EOF, which readStr reports as an empty string.
  var part = job.stream.readStr(4096)
  while part.len > 0:
    job.text.add part
    part = job.stream.readStr(4096)

proc endOf(text: string): string =
  ## The last 300 bytes of `text`, or all of it when it is shorter: a child's
  ## stderr can be a megabyte.
  text[max(0, text.len - 300) .. ^1]

proc wholeFailure(mode, stdoutText, stderrText: string, status: int): string =
  ## Why a `parts` or `full-pipe` child with these streams and exit `status` was not
  ## read whole, or "" when it was.
  let whole = firstPart & restPart(mode)
  if stdoutText != whole or stderrText != whole or status != 0:
    result =
      mode & " was not read whole (exit " & $status & ", " & $stdoutText.len & " and " &
      $stderrText.len & " of " & $whole.len & " bytes), its stderr ends:\n" &
      stderrText.endOf

if paramCount() == 0:
  var failures: seq[string] = @[]
  for mode in [
    "parts", "full-pipe", "check", "refused", "later", "named", "creation", "unseen",
    "other",
  ]:
    let child = startProcess(getAppFilename(), args = [mode], options = {})
    # Each thread drains one pipe. The main thread joins the stderr reader
    # before inspecting its buffer or closing the pipes.
    var
      output = (stream: child.outputStream, text: "")
      errors = (stream: child.errorStream, text: "")
      reader: Thread[ptr tuple[stream: Stream, text: string]]
    createThread(reader, drain, addr errors)
    drain(addr output)
    joinThread(reader)
    let status = child.waitForExit()
    child.close()
    if mode in ["parts", "full-pipe"]:
      let why = wholeFailure(mode, output.text, errors.text, status)
      if why.len > 0:
        failures.add why
    else:
      stdout.write output.text
      if errors.text.len > 0 or status != 0:
        failures.add mode & " wrote to stderr or failed (exit " & $status & "):\n" &
          errors.text
  doAssert failures.len == 0, failures.join("\n")
else:
  let tmp = createTempDir("damaged-", "", dir = testsDir / "bin")
  defer:
    removeDir(tmp)
  case paramStr(1)
  of "parts", "full-pipe":
    writeParts(paramStr(1))
  of "check":
    checkAlone(tmp)
  of "refused":
    checkRefused(tmp)
  of "later":
    checkLater(tmp)
  of "named":
    checkNamed(tmp)
  of "creation":
    checkCreation(tmp)
  of "unseen":
    checkUnseen(tmp)
  else:
    checkOther()
