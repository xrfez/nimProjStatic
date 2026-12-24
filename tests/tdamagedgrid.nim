## Whether a grid file is whole (private/gridcheck): empty, not a TIFF under a
## .tif name and cut short are refused, whatever the numbers in it say.
##
## Seen to fail, one guard removed at a time: the empty file, the read past the
## end (RangeDefect), either byte order mark, the version, BigTIFF's offset
## size, the value and the strip beyond the end (offset and length each), the
## type's length (division by zero, IndexDefect), the value kept in its entry,
## the name's case and .tiff; without the limit on reading, directories that
## point back never ended.

import std/[assertions, os, random, strutils, tempfiles]
import nimProjStatic/private/gridcheck
import fixtures

const conus = "us_noaa_conus.tif"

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
  let projTests = testsDir.parentDir / "build" / "src" / "proj-9.9.0" / "data" / "tests"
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

let tmp = createTempDir("damaged-", "", dir = testsDir / "bin")
try:
  checkAlone(tmp)
finally:
  removeDir(tmp)
