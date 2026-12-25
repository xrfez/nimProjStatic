# Whether a file PROJ asks for is whole enough to be handed to it: what the
# file callbacks of core.nim ask before they open a file below a grid
# directory. An empty file is refused whatever it is. A file named .tif or
# .tiff must begin as a TIFF or BigTIFF (either byte order), and every
# directory (those a directory names as below it, SubIFDs, too), every value
# kept outside its directory and every strip or tile (offset + byte count) must
# end inside the file: a download that stopped half way does not. The content is
# not read: a file of the right length with wrong bytes passes. Not part of the
# public API.
#
# The file is what a download left behind, so every number in it is taken as
# hostile: a position is compared with the file's length before it is used, a
# product is never formed (the length is divided instead), nothing is
# allocated, and the reading is bounded (`Source.left`). What is not
# understood but lies inside the file is accepted.

import std/strutils

const
  chunk = 512 # strips or tiles compared per read
  # Bytes per value of the TIFF types 1 (BYTE) to 18 (IFD8); 0: not a type.
  typeSizes = [0'u64, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4, 0, 0, 8, 8, 8]
  offsetTags = [273'u64, 324] # StripOffsets, TileOffsets
  countTags = [279'u64, 325] # StripByteCounts, TileByteCounts
  subDirsTag = 330'u64 # SubIFDs: where directories below this one start
  offsetTypes = [4'u64, 13, 16, 18] # LONG, IFD, LONG8, IFD8
  # How deep directories below directories are followed. Real files have one
  # level; a file whose directories name each other must not fill the stack.
  maxDepth = 8

type
  Source = object
    f: File
    size: uint64 # the file's length
    # Bytes it may still read before it stops following directories and
    # accepts the rest. The directories and tables of an intact file do not
    # overlap, so reading them (a value kept in its directory twice) takes
    # less than twice the file's length; directories that point back at each
    # other would take for ever.
    left: uint64
    bigEndian, bigTiff: bool

  Values = object # the values of one directory entry, all inside the file
    at: uint64 # where the first one is
    width: uint64 # bytes per value
    count: uint64

proc read(s: var Source, pos: uint64, buf: var openArray[byte]): bool =
  # Fills buf (never empty) from pos; false when that reaches beyond the end
  # of the file or cannot be read.
  let n = uint64(buf.len)
  result = pos <= s.size and n <= s.size - pos
  if result:
    s.left -= min(s.left, n)
    try:
      s.f.setFilePos(int64(pos))
      result = s.f.readBytes(buf, 0, buf.len) == buf.len
    except IOError:
      result = false

func uintAt(s: Source, buf: openArray[byte], at, width: int): uint64 =
  # The unsigned integer of width bytes at buf[at], in the file's byte order.
  result = 0
  for i in 0 ..< width:
    result =
      result shl 8 or
      buf[
        if s.bigEndian:
          at + i
        else:
          at + width - 1 - i
      ]

proc dataInside(s: var Source, offsets, counts: Values): bool =
  # Every strip or tile that has both an offset and a byte count ends inside
  # the file.
  result = true
  var offBuf, countBuf: array[chunk * 8, byte]
  let n = min(offsets.count, counts.count)
  var i = 0'u64
  while i < n:
    let m = min(n - i, chunk)
    if not s.read(
      offsets.at + i * offsets.width, offBuf.toOpenArray(0, int(m * offsets.width) - 1)
    ):
      return false
    if not s.read(
      counts.at + i * counts.width, countBuf.toOpenArray(0, int(m * counts.width) - 1)
    ):
      return false
    for k in 0 ..< int(m):
      let off = s.uintAt(offBuf, k * int(offsets.width), int(offsets.width))
      let bytes = s.uintAt(countBuf, k * int(counts.width), int(counts.width))
      if off > s.size or bytes > s.size - off:
        return false
    i += m

proc dirsInside(s: var Source, first: uint64, depth = 0): bool =
  # Every directory of the chain that starts at first, with the values, the
  # strips or tiles and the directories below it that it names, ends inside
  # the file.
  result = true
  let
    countLen = if s.bigTiff: 8 else: 2 # the number of entries
    entryLen = if s.bigTiff: 20'u64 else: 12
    # An entry: tag (2 bytes), type (2), number of values, then the values or
    # their offset (valueLen bytes each).
    valueLen = if s.bigTiff: 8 else: 4
  var at = first
  var buf: array[20, byte]
  while at != 0 and s.left > 0:
    if not s.read(at, buf.toOpenArray(0, countLen - 1)):
      return false
    let entries = s.uintAt(buf, 0, countLen)
    let body = at + uint64(countLen)
    var offsets, counts, subDirs: Values
    for i in 0'u64 ..< entries:
      let entryAt = body + i * entryLen
      if not s.read(entryAt, buf.toOpenArray(0, int(entryLen) - 1)):
        return false
      let tag = s.uintAt(buf, 0, 2)
      let kind = s.uintAt(buf, 2, 2)
      let width =
        if kind < uint64(typeSizes.len):
          typeSizes[kind]
        else:
          0
      if width > 0:
        var v = Values(
          at: entryAt + 4 + uint64(valueLen),
          width: width,
          count: s.uintAt(buf, 4, valueLen),
        )
        if v.count > uint64(valueLen) div width:
          # Too long for the entry: kept where its offset says.
          v.at = s.uintAt(buf, 4 + valueLen, valueLen)
          if v.at > s.size or v.count > (s.size - v.at) div width:
            return false
        if tag in offsetTags:
          offsets = v
        elif tag in countTags:
          counts = v
        elif tag == subDirsTag and kind in offsetTypes:
          subDirs = v
    if not s.dataInside(offsets, counts):
      return false
    var i = 0'u64
    while depth < maxDepth and i < subDirs.count:
      let width = int(subDirs.width)
      if not s.read(subDirs.at + i * subDirs.width, buf.toOpenArray(0, width - 1)):
        return false
      if not s.dirsInside(s.uintAt(buf, 0, width), depth + 1):
        return false
      inc i
    if not s.read(body + entries * entryLen, buf.toOpenArray(0, valueLen - 1)):
      return false
    at = s.uintAt(buf, 0, valueLen)

proc looksWhole*(f: File, size: int64, name: string): bool {.raises: [].} =
  ## False when the open file `f` of `size` bytes that PROJ asked for as
  ## `name` is empty, or is named .tif or .tiff and does not begin as a TIFF
  ## or has a directory, value, strip or tile that reaches beyond its end.
  ## Leaves the file position anywhere.
  result = size > 0
  let lower = name.toLowerAscii
  if result and (lower.endsWith(".tif") or lower.endsWith(".tiff")):
    var s = Source(f: f, size: uint64(size), left: 2 * uint64(size))
    var head: array[16, byte]
    result = s.read(0, head.toOpenArray(0, 7))
    if result:
      s.bigEndian = head[0] == byte('M')
      let version = s.uintAt(head, 2, 2)
      if head[0] notin [byte('I'), byte('M')] or head[1] != head[0]:
        result = false
      elif version == 42:
        result = s.dirsInside(s.uintAt(head, 4, 4))
      elif version == 43 and s.read(8, head.toOpenArray(8, 15)):
        # BigTIFF: offsets of 8 bytes, then the first directory's.
        s.bigTiff = true
        result = s.uintAt(head, 4, 2) == 8 and s.dirsInside(s.uintAt(head, 8, 8))
      else:
        result = false
