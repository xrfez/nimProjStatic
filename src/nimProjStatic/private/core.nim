# The handle types every public module shares, with their ownership hooks, and
# the translation of PROJ's errors into exceptions. The public modules re-export
# the types only, never the procs here.

import std/[options, os, strutils]
import abi, box, gridcheck
import ../errors

# libtiff's process-wide handlers otherwise print once or more per failed point.
discard TIFFSetErrorHandler(nil)
discard TIFFSetWarningHandler(nil)

when compileOption("threads"):
  template currentThread(): int =
    getThreadId() # cached in a threadvar

else:
  template currentThread(): int =
    0

type
  CrsKind* = enum
    ## The kinds of CRS PROJ's database list tells apart.
    ckGeographic2D ## longitude and latitude, such as EPSG:4326
    ckGeographic3D ## with an ellipsoidal height
    ckGeocentric ## Earth-centred X, Y, Z
    ckProjected ## a map projection, such as a UTM zone
    ckVertical ## heights or depths
    ckCompound ## a horizontal CRS with a vertical one
    ckOther
      ## any other kind: PROJ's list does not tell engineering and
      ## derived projected systems apart

  CtxObj = object
    h: ptr PJ_CONTEXT
    anyObject: ptr PJ # of this context: PROJ resets its error number only through one
    log: string # PROJ's error messages since the last clearLog
    gridDirs: seq[string] # absolute, in search order
    searchDirs: seq[string] # the same as PROJ gets them (see searchDir)
    realDirs: seq[string] # the same with every link resolved
    searched: int # how many, from the first: the search paths; links must end there
    damaged: seq[string] # the files refused when opened, as PROJ named them
    owner: int # the thread that made it: the only one to use it
    opName: string # the operation PROJ last said it switched to
    opChanged: bool # it did, since `track` began

  CtxRef* = ref CtxObj
    ## One PROJ context. Held by the `ProjContext` and by every object made
    ## with it, so the PROJ context goes only after the last of them.

  ProjContext* = object
    ## A PROJ context: the database connection, the grid directories and the
    ## error state that every CRS and transformer made with it uses.
    ##
    ## One context per thread: a context, and every `Crs` and `Transformer`
    ## made with it, must only be used by the thread that made it (PROJ's
    ## objects belong to their context, which is not thread-safe, and the
    ## references between them are not atomic). Every call checks this and
    ## raises `ProjThreadError` on another thread. A thread makes its own
    ## context with `newProjContext`.
    ##
    ## A `ProjContext` cannot be copied (move it, or pass it as a parameter).
    ## The CRS and transformers made with it keep the underlying PROJ context
    ## alive, so they stay valid after the `ProjContext` itself is gone.
    c: CtxRef

  CrsObj = object
    ctx: CtxRef
    pj: ptr PJ

  Crs* = object
    ## A coordinate reference system. Copies share one immutable PROJ object.
    ## A default `Crs` holds none (`isNil`); use one made by `newCrs`.
    r: ref CrsObj

proc `=destroy`(c: CtxObj) =
  if c.anyObject != nil:
    proj_destroy(c.anyObject) # before its context
  if c.h != nil:
    proj_context_destroy(c.h)
  `=destroy`(c.log)
  `=destroy`(c.gridDirs)
  `=destroy`(c.searchDirs)
  `=destroy`(c.realDirs)
  `=destroy`(c.damaged)
  `=destroy`(c.opName)

proc `=copy`(dst: var CtxObj, src: CtxObj) {.error.}
proc `=dup`(src: CtxObj): CtxObj {.error.}

proc `=copy`*(dst: var ProjContext, src: ProjContext) {.error.}
  ## A `ProjContext` cannot be copied: move it, or pass it as a parameter.

proc `=dup`*(src: ProjContext): ProjContext {.error.}
  ## A `ProjContext` cannot be copied: move it, or pass it as a parameter.

proc `=destroy`(c: CrsObj) =
  if c.pj != nil:
    proj_destroy(c.pj) # before the context it was made with
  `=destroy`(c.ctx)

proc `=copy`(dst: var CrsObj, src: CrsObj) {.error.}
proc `=dup`(src: CrsObj): CrsObj {.error.}

# ------------------------------------------------------------- context --

const
  # What proj_trans logs at the debug level when it switches to another of
  # its operations (src/trans.cpp), on the first point, a retry or its last
  # resort: never for a point that uses the same one.
  usingPrefix = "Using coordinate operation "
  fallbackSuffix = " as a fallback due to lack of more appropriate operations"

proc onLog(appData: pointer, level: cint, msg: ptr ConstChar) {.cdecl, raises: [].} =
  # PROJ's messages go here instead of stderr; the error raised for a failed
  # call carries them. Debug messages come only while `track`ing.
  if msg != nil:
    let c = cast[ptr CtxObj](appData)
    let m = cast[cstring](msg)
    if level == PJ_LOG_ERROR:
      if c.log.len < 4000:
        if c.log.len > 0:
          c.log.add "; "
        c.log.add $m
    elif level == PJ_LOG_DEBUG:
      let n = m.len
      var i = 0
      while i < usingPrefix.len and i < n and m[i] == usingPrefix[i]:
        inc i
      if i == usingPrefix.len:
        # The name, into the same string (no allocation once it is long
        # enough).
        c.opName.setLen n - i
        if n > i:
          copyMem(addr c.opName[0], addr m[i], n - i)
        if c.opName.endsWith(fallbackSuffix):
          c.opName.setLen c.opName.len - fallbackSuffix.len
        c.opChanged = true

# ----------------------------------------------------------- file access --
# Every file PROJ opens itself (grids, proj.ini, init files) goes through
# these callbacks. They open only (a) a file below one of the context's grid
# directories, by an absolute path PROJ built from its search paths or was
# given, which is still below one (as resolved) once links are resolved, and (b) a file compiled into the library, by its bare name. Anything
# else does not exist: not the working directory, PROJ_DATA, PROJ's user
# directory or an installation. Nothing is ever written. SQLite does not use
# these: the embedded proj.db is read from memory by SQLite itself.
#
# A file below a grid directory that is empty, or a GeoTIFF that is cut short
# (gridcheck), does not exist for PROJ either: it goes on to the next
# directory and, with none, counts the grid as missing. The context remembers
# the path, so that the reports can say the file is there but damaged.

type OpenFile = object
  f: File # nil for a file in the library
  data: ptr UncheckedArray[uint8] # the library's copy, else nil
  size, pos: uint64

const dirSeparators =
  when defined(windows):
    {'/', '\\'}
  else:
    {'/'}

when defined(windows):
  proc c_fseek(
    f: File, offset: int64, whence: cint
  ): cint {.importc: "_fseeki64", header: "<stdio.h>".}

  proc c_ftell(f: File): int64 {.importc: "_ftelli64", header: "<stdio.h>".}
else:
  proc c_fseek(
    f: File, offset: int64, whence: cint
  ): cint {.importc: "fseeko", header: "<stdio.h>".}

  proc c_ftell(f: File): int64 {.importc: "ftello", header: "<stdio.h>".}
proc c_fread(
  buf: pointer, size, n: csize_t, f: File
): csize_t {.importc: "fread", header: "<stdio.h>".}

proc c_fclose(f: File): cint {.importc: "fclose", header: "<stdio.h>".}

func safeRest(rest: openArray[char]): bool =
  # A path below a directory: no empty, "." or ".." part, so it stays below.
  result = rest.len > 0
  var start = 0
  for i in 0 .. rest.len:
    if i == rest.len or rest[i] in dirSeparators:
      let n = i - start
      if n == 0 or (n == 1 and rest[start] == '.') or
          (n == 2 and rest[start] == '.' and rest[start + 1] == '.'):
        return false
      start = i + 1

func searchDir*(dir: string, separators = dirSeparators): string =
  ## `dir` without the separators it ends with: PROJ puts one between a search
  ## path and a file's name, whatever the path ends with. A root is then what
  ## stands before its separator: "" for "/", "C:" for "C:\".
  var n = dir.len
  while n > 0 and dir[n - 1] in separators:
    dec n
  result = dir.substr(0, n - 1)

func belowGridDir(c: CtxObj, name: string): bool =
  # name is a file below one of the grid directories searched, and not a
  # proj.ini (PROJ's settings come from the library only).
  for dir in c.searchDirs.toOpenArray(0, c.searched - 1):
    let n = dir.len
    if name.len > n and name[n] in dirSeparators and name.startsWith(dir) and
        name.toOpenArray(n + 1, name.high).safeRest:
      var base = name.len
      while base > 0 and name[base - 1] notin dirSeparators:
        dec base
      return not (name.len - base == "proj.ini".len and name.endsWith("proj.ini"))
  false

# A link below a grid directory may lead anywhere: the file opened must also
# be below a grid directory once every link is resolved.

func below(path, dir: string): bool =
  # path is strictly below dir (both resolved).
  if dir.len == 0 or path.len <= dir.len:
    return false
  var n = dir.len
  if dir[n - 1] notin dirSeparators:
    if path[n] notin dirSeparators:
      return false
    inc n
  result = path.len > n
  when defined(windows): # the file system ignores case
    for i in 0 ..< dir.len:
      if toLowerAscii(path[i]) != toLowerAscii(dir[i]):
        return false
  else:
    result = result and path.startsWith(dir)

func belowRealDir(c: CtxObj, real: string): bool =
  for dir in c.realDirs.toOpenArray(0, c.searched - 1):
    if real.below(dir):
      return true
  false

when defined(windows):
  {.passC: "-D_WIN32_WINNT=0x0A00".}
  type WinHandle {.importc: "HANDLE", header: "<windows.h>".} = pointer
  let invalidHandle = cast[WinHandle](-1) # INVALID_HANDLE_VALUE
  const
    fileFlagBackupSemantics = 0x02000000'u32
    openExisting = 3'u32
    shareAll = 7'u32 # read, write, delete
  proc getFinalPathNameByHandleW(
    h: WinHandle, buf: WideCString, size: uint32, flags: uint32
  ): uint32 {.importc: "GetFinalPathNameByHandleW", stdcall, header: "<windows.h>".}

  proc createFileW(
    name: WideCString,
    access, share: uint32,
    security: pointer,
    disposition, flags: uint32,
    templ: pointer,
  ): WinHandle {.importc: "CreateFileW", stdcall, header: "<windows.h>".}

  proc closeHandle(
    h: WinHandle
  ): int32 {.importc: "CloseHandle", stdcall, header: "<windows.h>".}

  proc c_get_osfhandle(fd: cint): int {.importc: "_get_osfhandle", header: "<io.h>".}
  proc c_fileno(f: File): cint {.importc: "_fileno", header: "<stdio.h>".}

  proc finalPath(h: WinHandle): string =
    # The path of an open file or directory, links resolved, without the
    # "\\?\" prefix; "" when it cannot be told.
    result = ""
    if h != invalidHandle:
      var buf = newWideCString(newString(1024))
      let n = getFinalPathNameByHandleW(h, buf, 1024, 0)
      if n > 0 and n < 1024:
        result = $buf
        if result.startsWith("\\\\?\\UNC\\"):
          result = "\\\\" & result.substr(8)
        elif result.startsWith("\\\\?\\"):
          result = result.substr(4)

  proc realDir(dir: string): string =
    let h = createFileW(
      newWideCString(dir), 0, shareAll, nil, openExisting, fileFlagBackupSemantics, nil
    )
    result = finalPath(h)
    if h != invalidHandle:
      discard closeHandle(h)

  proc realOfOpen(f: File): string =
    finalPath(cast[WinHandle](c_get_osfhandle(c_fileno(f))))

else:
  proc realPath(path: string): string =
    # path with every link resolved; "" when it does not exist.
    try:
      result = expandFilename(path)
    except CatchableError:
      result = ""

  proc realDir(dir: string): string =
    realPath(dir)

func isBare(name: openArray[char]): bool =
  result = name.len > 0
  for ch in name:
    if ch in dirSeparators:
      return false

proc embedded(name: ptr ConstChar, size: var cuint): ptr UncheckedArray[uint8] =
  size = 0
  result = pj_get_embedded_resource(name, addr size)

proc whole(c: ptr CtxObj, f: File, name: string): bool =
  # f, opened for PROJ as name, passes gridcheck and is at its start again;
  # else name is remembered, once.
  result = c_fseek(f, 0, 2) == 0 and looksWhole(f, c_ftell(f), name)
  if result:
    result = c_fseek(f, 0, 0) == 0
  elif name notin c.damaged:
    c.damaged.add name

proc openBelow(c: ptr CtxObj, name: string): File =
  # The file name, open at its start, when it is one PROJ may read: below a
  # grid directory, also once links are resolved, and whole; else nil.
  result = nil
  if c[].belowGridDir(name):
    when defined(windows):
      if open(result, name, fmRead):
        if not c[].belowRealDir(realOfOpen(result)):
          discard c_fclose(result)
          result = nil
    else:
      let real = realPath(name)
      if c[].belowRealDir(real):
        discard open(result, real, fmRead)
    if result != nil and not c.whole(result, name):
      discard c_fclose(result)
      result = nil

proc onOpen(
    ctx: ptr PJ_CONTEXT,
    filename: ptr ConstChar,
    access: PROJ_OPEN_ACCESS,
    userData: pointer,
): ptr PROJ_FILE_HANDLE {.cdecl, raises: [], gcsafe.} =
  result = nil
  if filename != nil and access == PROJ_OPEN_ACCESS_READ_ONLY:
    let name = $cast[cstring](filename)
    let c = cast[ptr CtxObj](userData)
    if isBare(name):
      var size: cuint
      let data = embedded(filename, size)
      if data != nil:
        let h = createShared(OpenFile)
        h[] = OpenFile(data: data, size: uint64(size))
        result = cast[ptr PROJ_FILE_HANDLE](h)
    else:
      let f = c.openBelow(name)
      if f != nil:
        let h = createShared(OpenFile)
        h[] = OpenFile(f: f)
        result = cast[ptr PROJ_FILE_HANDLE](h)

proc onRead(
    ctx: ptr PJ_CONTEXT,
    fh: ptr PROJ_FILE_HANDLE,
    buffer: pointer,
    sizeBytes: csize_t,
    userData: pointer,
): csize_t {.cdecl, raises: [], gcsafe.} =
  let h = cast[ptr OpenFile](fh)
  if h.f != nil:
    result = c_fread(buffer, 1, sizeBytes, h.f)
  elif h.pos >= h.size:
    result = 0
  else:
    let n = min(uint64(sizeBytes), h.size - h.pos)
    copyMem(buffer, addr h.data[h.pos], n)
    h.pos += n
    result = csize_t(n)

proc onWrite(
    ctx: ptr PJ_CONTEXT,
    fh: ptr PROJ_FILE_HANDLE,
    buffer: ptr ConstVoid,
    sizeBytes: csize_t,
    userData: pointer,
): csize_t {.cdecl, raises: [], gcsafe.} =
  0 # opened read-only

proc onSeek(
    ctx: ptr PJ_CONTEXT,
    fh: ptr PROJ_FILE_HANDLE,
    offset: clonglong,
    whence: cint,
    userData: pointer,
): cint {.cdecl, raises: [], gcsafe.} =
  let h = cast[ptr OpenFile](fh)
  if h.f != nil:
    result = cint(c_fseek(h.f, offset, whence) == 0)
  else:
    let base =
      case whence
      of 0:
        # SEEK_SET
        0'i64
      of 1:
        # SEEK_CUR
        int64(h.pos)
      else:
        # SEEK_END
        int64(h.size)
    let p = base + offset
    result = cint(p >= 0)
    if p >= 0:
      h.pos = uint64(p)

proc onTell(
    ctx: ptr PJ_CONTEXT, fh: ptr PROJ_FILE_HANDLE, userData: pointer
): culonglong {.cdecl, raises: [], gcsafe.} =
  let h = cast[ptr OpenFile](fh)
  if h.f != nil:
    culonglong(max(c_ftell(h.f), 0))
  else:
    culonglong(h.pos)

proc onClose(
    ctx: ptr PJ_CONTEXT, fh: ptr PROJ_FILE_HANDLE, userData: pointer
) {.cdecl, raises: [], gcsafe.} =
  let h = cast[ptr OpenFile](fh)
  if h.f != nil:
    discard c_fclose(h.f)
  freeShared(h)

proc onExists(
    ctx: ptr PJ_CONTEXT, filename: ptr ConstChar, userData: pointer
): cint {.cdecl, raises: [], gcsafe.} =
  result = 0
  if filename != nil:
    let name = $cast[cstring](filename)
    if isBare(name):
      var size: cuint
      result = cint(embedded(filename, size) != nil)
    elif cast[ptr CtxObj](userData)[].belowGridDir(name):
      let c = cast[ptr CtxObj](userData)
      when defined(windows):
        var f: File
        if open(f, name, fmRead):
          result = cint(c[].belowRealDir(realOfOpen(f)))
          discard c_fclose(f)
      else:
        let real = realPath(name)
        result = cint(c[].belowRealDir(real) and fileExists(real))

proc onRefuse(
    ctx: ptr PJ_CONTEXT, filename: ptr ConstChar, userData: pointer
): cint {.cdecl, raises: [], gcsafe.} =
  0 # mkdir, unlink: nothing is ever created or removed

proc onRename(
    ctx: ptr PJ_CONTEXT, oldPath, newPath: ptr ConstChar, userData: pointer
): cint {.cdecl, raises: [], gcsafe.} =
  0

proc foreignThread(c: CtxRef) {.noinline, noreturn.} =
  raise (ref ProjThreadError)(
    msg:
      "a PROJ object made on thread " & $c.owner & " used on thread " & $currentThread() &
      ": make a context per thread"
  )

var fullSearches* {.threadvar.}: int
  ## How many full operation searches this thread ran (for the tests).
var crsAreasMade* {.threadvar.}: int
  ## For how many transformers this thread made the areas of the two CRS (for
  ## the tests).

when defined(nimProjStaticRunner):
  var failFullSearches* {.threadvar.}: int
    ## The test runner's builds: the next this many full searches fail.

proc emptyTransformer*() {.noinline, noreturn.} =
  ## Raises `AssertionDefect`: a default or moved-from `Transformer` used.
  raise newException(AssertionDefect, "use of a default or moved-from Transformer")

template checkThread*(c: CtxRef) =
  ## Raises `ProjThreadError` unless this is the thread that made `c`.
  if c.owner != currentThread():
    foreignThread(c)

proc handle*(c: CtxRef): ptr PJ_CONTEXT {.inline.} =
  ## The PROJ context.
  c.h

proc clearLog*(c: CtxRef) {.inline.} =
  ## Forgets PROJ's logged messages and its error number: before a call whose
  ## failure is to show its own reason, and after one that succeeded.
  c.log.setLen 0
  proj_errno_reset(c.anyObject)

template track*(c: CtxRef, body: untyped) =
  ## Runs `body` (a call of proj_trans) with PROJ telling which of its
  ## operations it switches to: `opChanged`, `opName`.
  c.opChanged = false
  proj_log_level(c.h, PJ_LOG_DEBUG)
  body
  proj_log_level(c.h, PJ_LOG_ERROR)

proc opChanged*(c: CtxRef): bool {.inline.} =
  ## PROJ switched to another of its operations during the last `track`.
  c.opChanged

proc opName*(c: CtxRef): lent string {.inline.} =
  ## The name of the operation PROJ last switched to.
  c.opName

proc failure*[T: ProjError](
    kind: typedesc[T], what: string, c: CtxRef, code: cint
): ref T =
  ## A `kind` error: `what` failed, with PROJ's logged messages, else the text
  ## of its error number `code`.
  var why = c.log
  if why.len == 0 and code != 0:
    why = $proj_context_errno_string(c.h, code)
  if why.len == 0:
    why = "PROJ gave no reason"
  c.clearLog()
  result = (ref T)(msg: what & ": " & why, code: int(code))

proc applySearchPaths(c: CtxRef) =
  # PROJ looks for a grid by name in its search paths: the grid directories
  # searched.
  # What it may open in the end is decided by the file callbacks above. Set
  # again, they also drop PROJ's record of where it found which file.
  let arr = allocCStringArray(c.searchDirs.toOpenArray(0, c.searched - 1))
  proj_context_set_search_paths(c.h, cint(c.searched), arr.toConst)
  deallocCStringArray(arr)

proc openDatabase(c: CtxRef) =
  # The database inside the library, never a proj.db on the disk: the path is
  # set explicitly, so PROJ never searches for one. Opening it again also
  # drops PROJ's cache of which grids exist, and with it the record of the
  # files refused: PROJ asks for each again.
  #
  # With no auxiliary database PROJ attaches those PROJ_AUX_DB names (a
  # planted one adds CRS and operations; a bad path breaks every context).
  # One empty in-memory database as the auxiliary one: PROJ then reads no
  # variable, and the empty database adds nothing (PROJ accepts databases
  # without its tables).
  c.damaged.setLen 0
  var aux = [cstring":memory:", nil]
  if proj_context_set_database_path(
    c.h, EmbeddedProjDb, cast[ConstCStringArray](addr aux), nil.ConstCStringArray
  ) == 0:
    raise failure(
      ProjError, "cannot open the embedded PROJ database", c, proj_context_errno(c.h)
    )

proc newContextState*(): CtxRef =
  ## A PROJ context that uses the embedded database only, logs into the
  ## context, has network access off and finds files in no directory yet.
  result = CtxRef(h: proj_context_create(), owner: currentThread())
  if result.h == nil:
    raise (ref ProjError)(msg: "PROJ could not create a context")
  proj_log_level(result.h, PJ_LOG_ERROR)
  proj_log_func(result.h, addr result[], onLog)
  # PROJ copies the callbacks; the user data is the CtxObj, which outlives the
  # PROJ context (its destructor destroys it).
  var api = PROJ_FILE_API(
    version: 1,
    open_cbk: onOpen,
    read_cbk: onRead,
    write_cbk: onWrite,
    seek_cbk: onSeek,
    tell_cbk: onTell,
    close_cbk: onClose,
    exists_cbk: onExists,
    mkdir_cbk: onRefuse,
    unlink_cbk: onRefuse,
    rename_cbk: onRename,
  )
  if proj_context_set_fileapi(result.h, addr api, addr result[]) == 0:
    raise (ref ProjError)(msg: "PROJ refused the file access callbacks")
  # A coordinate system: PROJ makes one without opening its database, whose path
  # is not set yet.
  result.anyObject =
    proj_create_ellipsoidal_2D_cs(result.h, PJ_ELLPS2D_LONGITUDE_LATITUDE, nil, 0)
  if result.anyObject == nil:
    raise (ref ProjError)(msg: "PROJ could not create an object in a new context")
  # PROJ's own folder for downloaded grids: set, so that PROJ does not look
  # for one ($HOME, XDG_DATA_HOME, PROJ_USER_WRITABLE_DIRECTORY); never
  # created or read (the file callbacks refuse it).
  proj_context_set_user_writable_directory(
    result.h, "/nonexistent-nimProjStatic-user-directory", 0
  )
  result.applySearchPaths()
  result.openDatabase()
  # PROJ is built without network code; this also reads PROJ's settings
  # (proj.ini) now, from the library, before any grid directory is added.
  discard proj_context_set_enable_network(result.h, 0)
  result.clearLog()

proc gridDirs*(c: CtxRef): lent seq[string] {.inline.} =
  ## The grid directories, absolute, in search order, as they were given.
  c.gridDirs

proc damagedFiles*(c: CtxRef): lent seq[string] {.inline.} =
  ## The files refused as damaged since PROJ last forgot which grids exist,
  ## as PROJ named them, each once (for the tests).
  c.damaged

iterator pathsOf(c: CtxRef, name: string): string =
  # The paths PROJ tries for the grid `name`, in its order: a full path is
  # taken as it is, any other name is looked for in each directory searched.
  # The file callbacks refuse what does not fit (a bare name as it is, a full
  # path below another directory).
  yield name
  for i in 0 ..< c.searched:
    yield c.searchDirs[i] & DirSep & name

proc damagedPaths*(c: CtxRef, name: string): seq[string] =
  ## The paths of the files PROJ tried for the grid `name` (a file name, or a
  ## path as in a PROJ string, without the @ of an optional grid) and that were
  ## refused as damaged (see gridcheck), in search order (twice in a directory
  ## named twice).
  result = @[]
  for path in c.pathsOf(name):
    if path in c.damaged:
      result.add path

proc damagedPath*(c: CtxRef, name: string): string =
  ## The first of `damagedPaths`; "" when there is none.
  result = ""
  for path in c.pathsOf(name):
    if path in c.damaged:
      return path

proc findGrid*(c: CtxRef, name: string): string =
  ## The path of the file PROJ would read for the grid `name`, looked for now;
  ## "" when there is none. A damaged file on the way is remembered.
  result = ""
  for path in c.pathsOf(name):
    let f = openBelow(addr c[], path)
    if f != nil:
      discard c_fclose(f)
      return path

proc searchGridDirs(c: CtxRef, count: int) =
  # Opens files in the first `count` grid directories only from now on. PROJ
  # remembers which grids it found and which not: setting its search paths and
  # reopening the database forget that.
  c.searched = count
  c.applySearchPaths()
  c.openDatabase()
  c.clearLog()

proc addGridDir*(c: CtxRef, dir: string) =
  ## Appends `dir` (absolute) to the search paths: new transformers see its
  ## grids.
  c.gridDirs.add dir
  c.searchDirs.add searchDir(dir)
  c.realDirs.add realDir(dir)
  c.searchGridDirs(c.gridDirs.len)

template withGridDirs*(c: CtxRef, count: int, body: untyped) =
  ## Runs `body` (a search) with only the first `count` grid directories, and
  ## searches all of them again after it, also when it raises. PROJ forgets
  ## which grids exist before and after; nothing is done when these are all.
  let fewer = count != c.gridDirs.len
  try:
    if fewer:
      c.searchGridDirs(count)
    body
  finally:
    if fewer:
      c.searchGridDirs(c.gridDirs.len)

proc toContext*(c: sink CtxRef): ProjContext {.inline.} =
  ## The public handle of `c`.
  ProjContext(c: c)

proc emptyUse(what: string) {.noinline, noreturn.} =
  # Using an object that holds nothing is a programming error, so a Defect;
  # raised explicitly, so -d:danger keeps the check.
  raise newException(AssertionDefect, "use of " & what)

proc isNil*(ctx: ProjContext): bool {.inline.} =
  ## True for a default or moved-from `ProjContext`, which holds no context.
  ## Using one raises `AssertionDefect`. Checks the thread otherwise.
  if ctx.c != nil:
    ctx.c.checkThread()
  ctx.c == nil

proc state*(ctx: ProjContext): CtxRef {.inline.} =
  ## The context's state, after checking the thread.
  if ctx.c == nil:
    emptyUse("a default or moved-from ProjContext")
  ctx.c.checkThread()
  ctx.c

# ----------------------------------------------------------------- CRS --

proc toCrs*(c: CtxRef, pj: ptr PJ): Crs {.inline.} =
  ## Takes ownership of `pj`, made with `c`.
  Crs(r: (ref CrsObj)(ctx: c, pj: pj))

proc isNil*(c: Crs): bool {.inline.} =
  ## True for a default or moved-from `Crs`, which holds no CRS; the `errors`
  ## module says what using one does. Checks the thread otherwise.
  if c.r != nil:
    c.r.ctx.checkThread()
  c.r == nil

proc pj*(c: Crs): ptr PJ {.inline.} =
  ## The PROJ object, after checking the thread.
  if c.r == nil:
    emptyUse("an empty Crs")
  c.r.ctx.checkThread()
  c.r.pj

proc ctxOf*(c: Crs): CtxRef {.inline.} =
  ## The context `c` was made with, after checking the thread.
  if c.r == nil:
    emptyUse("an empty Crs")
  c.r.ctx.checkThread()
  c.r.ctx

# ------------------------------------------------------- facts of a CRS --

proc kindOf*(t: PJ_TYPE): CrsKind =
  if t == PJ_TYPE_GEOGRAPHIC_2D_CRS:
    ckGeographic2D
  elif t == PJ_TYPE_GEOGRAPHIC_3D_CRS:
    ckGeographic3D
  elif t == PJ_TYPE_GEOCENTRIC_CRS:
    ckGeocentric
  elif t == PJ_TYPE_PROJECTED_CRS:
    ckProjected
  elif t == PJ_TYPE_VERTICAL_CRS:
    ckVertical
  elif t == PJ_TYPE_COMPOUND_CRS:
    ckCompound
  else:
    ckOther

proc statedArea*(
    c: CtxRef, pj: ptr PJ, usage: cint, name: ptr ptr ConstChar
): Option[LonLatBox] =
  var w, s, e, n: cdouble
  let hasArea =
    proj_get_area_of_use_ex(c.h, pj, usage, addr w, addr s, addr e, addr n, name) != 0
  # PROJ gives -1000 for a bound it does not know.
  if hasArea and w > -1000 and s > -1000 and e > -1000 and n > -1000:
    result = some(LonLatBox(west: w, south: s, east: e, north: n))
