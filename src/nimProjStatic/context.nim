## PROJ contexts: where the database and grid files come from.
##
## A context reads the EPSG database compiled into this package, never a
## `proj.db` on the disk or a database named by `PROJ_AUX_DB`, and opens only
## the grid files below the directories given to it (and PROJ's own small
## files compiled into the library): never the working directory,
## `PROJ_DATA`, PROJ's user directory, a PROJ installation or a path a PROJ
## string names elsewhere. Network access is not compiled in, so a missing
## grid is never fetched: it is reported (see `transform.betterAnywhere`).

import std/os
import private/[abi, core]
when defined(nimProjStaticExternalSqlite):
  import private/sqlitecheck
  import errors

export core.ProjContext

proc newProjContext*(gridDirs: openArray[string] = []): ProjContext =
  ## A new context, searching `gridDirs` for grid files, in that order.
  ## Make one per thread: using it, or what is made with it, on another
  ## raises `ProjThreadError`. Raises `ValueError` for a directory that does
  ## not exist, `ProjError` if PROJ cannot set up the context, and `OSError`
  ## when the current directory cannot be read.
  ##
  ## With `-d:nimProjStaticExternalSqlite` (the program supplies SQLite), it
  ## first checks that this SQLite suits PROJ (thread-safe, 3.11 or newer) and
  ## raises `ProjError` with the reason before PROJ opens its database. The
  ## check is two calls into SQLite, made on every call; with the bundled
  ## SQLite it is compiled out.
  runnableExamples:
    let ctx = newProjContext()
    doAssert ctx.gridDirectories.len == 0
  when defined(nimProjStaticExternalSqlite):
    let problem = sqliteProblem()
    if problem.len > 0:
      raise (ref ProjError)(msg: problem)
  let c = newContextState()
  for dir in gridDirs:
    if not dirExists(dir):
      raise newException(ValueError, "grid directory does not exist: " & dir)
    c.addGridDir absolutePath(dir)
  result = toContext(c)

proc addGridDirectory*(ctx: var ProjContext, dir: string) =
  ## Adds `dir` to the directories searched for grid files, after those
  ## already there. Transformers made afterwards can use its grids. A
  ## `Transformer` made before keeps its operations, and its reports
  ## (`candidates`, `betterAt`) do not count the grids of `dir`, but at transform
  ## time it may still read one of them: make a new transformer after adding a
  ## folder. Raises `ValueError` if `dir` does not exist, and `OSError` when the
  ## current directory cannot be read.
  if not dirExists(dir):
    raise newException(ValueError, "grid directory does not exist: " & dir)
  ctx.state.addGridDir absolutePath(dir)

proc gridDirectories*(ctx: ProjContext): seq[string] =
  ## The directories searched for grid files, in search order: as given, a
  ## relative one made absolute. A separator at the end is kept here; the paths
  ## of grid files (`GridUse.path`) have one separator after the directory.
  ctx.state.gridDirs

proc projVersion*(): string =
  ## The PROJ release compiled into this package, such as "9.9.0".
  runnableExamples:
    doAssert projVersion().len > 0
  let i = proj_info()
  $i.major & "." & $i.minor & "." & $i.patch

proc databaseMetadata*(ctx: ProjContext, key: string): string =
  ## A value from the embedded database's metadata table, or "" when it has
  ## no `key`. Keys include "EPSG.VERSION" (the EPSG dataset's version, such as
  ## "v12.029"), "EPSG.DATE" and "PROJ.VERSION".
  runnableExamples:
    let ctx = newProjContext()
    doAssert ctx.databaseMetadata("EPSG.VERSION").len > 0
  let c = ctx.state
  let v = proj_context_get_database_metadata(c.handle, key.cstring)
  c.clearLog()
  result =
    if v == nil:
      ""
    else:
      $v
