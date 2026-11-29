# The handle types every public module shares, with their ownership hooks, and
# the translation of PROJ's errors into exceptions. The public modules re-export
# the types only, never the procs here.

import std/os
import abi
import ../errors

type
  CtxObj = object
    h: ptr PJ_CONTEXT
    log: string            # PROJ's error messages since the last clearLog
    gridDirs: seq[string]  # absolute, in search order

  CtxRef* = ref CtxObj
    ## One PROJ context. Held by the `ProjContext` and by every object made
    ## with it, so the PROJ context goes only after the last of them.

  ProjContext* = object
    ## A PROJ context: the database connection, the grid directories and the
    ## error state that every CRS and transformer made with it uses.
    ##
    ## One context per thread: a context, and every `Crs` and `Transformer`
    ## made with it, must only be used by the thread that made it (PROJ's own
    ## rule for its contexts). A thread makes its own with `newProjContext`.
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
  if c.h != nil:
    proj_context_destroy(c.h)
  `=destroy`(c.log)
  `=destroy`(c.gridDirs)

proc `=copy`(dst: var CtxObj; src: CtxObj) {.error.}
proc `=dup`(src: CtxObj): CtxObj {.error.}

proc `=copy`*(dst: var ProjContext; src: ProjContext) {.error.}
proc `=dup`*(src: ProjContext): ProjContext {.error.}

proc `=destroy`(c: CrsObj) =
  if c.pj != nil:
    proj_destroy(c.pj) # before the context it was made with
  `=destroy`(c.ctx)

proc `=copy`(dst: var CrsObj; src: CrsObj) {.error.}
proc `=dup`(src: CrsObj): CrsObj {.error.}

# ------------------------------------------------------------- context --

proc onLog(appData: pointer; level: cint; msg: ptr ConstChar) {.cdecl,
    raises: [].} =
  # PROJ's messages go here instead of stderr; the error raised for a failed
  # call carries them.
  if level == PJ_LOG_ERROR and msg != nil:
    let c = cast[ptr CtxObj](appData)
    if c.log.len < 4000:
      if c.log.len > 0:
        c.log.add "; "
      c.log.add $cast[cstring](msg)

proc handle*(c: CtxRef): ptr PJ_CONTEXT {.inline.} = c.h

proc clearLog*(c: CtxRef) {.inline.} = c.log.setLen 0

proc failure*[T: ProjError](kind: typedesc[T]; what: string; c: CtxRef;
    code: cint): ref T =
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
  # A context with search paths looks for files only there (and in the
  # library): never in PROJ_DATA, PROJ's user directory or an installation.
  # With no grid directory, the one path is this program's file, which is not
  # a directory, so nothing can be found under it.
  var paths = c.gridDirs
  if paths.len == 0:
    paths.add getAppFilename()
  let arr = allocCStringArray(paths)
  proj_context_set_search_paths(c.h, cint(paths.len), arr.toConst)
  deallocCStringArray(arr)

proc openDatabase(c: CtxRef) =
  # The database inside the library, never a proj.db on the disk: the path is
  # set explicitly, so PROJ never searches for one. Opening it again also
  # drops PROJ's cache of which grids exist.
  if proj_context_set_database_path(c.h, EmbeddedProjDb, nil.ConstCStringArray,
      nil.ConstCStringArray) == 0:
    raise failure(ProjError, "cannot open the embedded PROJ database", c,
      proj_context_errno(c.h))

proc newContextState*(): CtxRef =
  ## A PROJ context that uses the embedded database only, logs into the
  ## context, has network access off and finds files in no directory yet.
  result = CtxRef(h: proj_context_create())
  if result.h == nil:
    raise (ref ProjError)(msg: "PROJ could not create a context")
  proj_log_level(result.h, PJ_LOG_ERROR)
  proj_log_func(result.h, addr result[], onLog)
  result.applySearchPaths()
  result.openDatabase()
  # PROJ is built without network code; this also reads PROJ's settings
  # (proj.ini) now, from the library, before any grid directory is added.
  discard proj_context_set_enable_network(result.h, 0)
  result.clearLog()

proc gridDirs*(c: CtxRef): lent seq[string] {.inline.} = c.gridDirs

proc addGridDir*(c: CtxRef; dir: string) =
  ## Appends `dir` (absolute) to the search paths. PROJ remembers which grids
  ## it found and which not: reopening the database forgets that, so new
  ## transformers see the grids of `dir`.
  c.gridDirs.add dir
  c.applySearchPaths()
  c.openDatabase()
  c.clearLog()

proc toContext*(c: sink CtxRef): ProjContext {.inline.} = ProjContext(c: c)

proc state*(ctx: ProjContext): CtxRef {.inline.} =
  assert ctx.c != nil, "use of a moved-from ProjContext"
  ctx.c

# ----------------------------------------------------------------- CRS --

proc toCrs*(c: CtxRef; pj: ptr PJ): Crs {.inline.} =
  ## Takes ownership of `pj`, made with `c`.
  Crs(r: (ref CrsObj)(ctx: c, pj: pj))

proc isNil*(c: Crs): bool {.inline.} =
  ## True for a default `Crs`, which holds no CRS.
  c.r == nil

proc pj*(c: Crs): ptr PJ {.inline.} =
  assert c.r != nil, "use of an empty Crs"
  c.r.pj

proc ctxOf*(c: Crs): CtxRef {.inline.} =
  assert c.r != nil, "use of an empty Crs"
  c.r.ctx
