## PROJ contexts: where the database and grid files come from.
##
## A context reads the EPSG database compiled into this package, never a
## `proj.db` on the disk, and finds grid files only in the directories given to
## it: never through `PROJ_DATA`, PROJ's user directory or a PROJ installation.
## Network access is not compiled in, so a missing grid is never fetched: it is
## reported (see `transform.skippedBetter`).

import std/os
import private/[abi, core]

export core.ProjContext

proc newProjContext*(gridDirs: openArray[string] = []): ProjContext =
  ## A new context, searching `gridDirs` for grid files, in that order.
  ## Make one per thread. Raises `ValueError` for a directory that does not
  ## exist, `ProjError` if PROJ cannot set up the context.
  runnableExamples:
    let ctx = newProjContext()
    doAssert ctx.gridDirectories.len == 0
  let c = newContextState()
  for dir in gridDirs:
    if not dirExists(dir):
      raise newException(ValueError, "grid directory does not exist: " & dir)
    c.addGridDir absolutePath(dir)
  result = toContext(c)

proc addGridDirectory*(ctx: var ProjContext; dir: string) =
  ## Adds `dir` to the directories searched for grid files, after those
  ## already there. Transformers made afterwards can use its grids; a
  ## `Transformer` made before keeps the operations it chose. Raises
  ## `ValueError` if `dir` does not exist.
  if not dirExists(dir):
    raise newException(ValueError, "grid directory does not exist: " & dir)
  ctx.state.addGridDir absolutePath(dir)

proc gridDirectories*(ctx: ProjContext): seq[string] =
  ## The directories searched for grid files (absolute), in search order.
  ctx.state.gridDirs

proc projVersion*(): string =
  ## The PROJ release compiled into this package, such as "9.9.0".
  runnableExamples:
    doAssert projVersion().len > 0
  let i = proj_info()
  $i.major & "." & $i.minor & "." & $i.patch

proc databaseMetadata*(ctx: ProjContext; key: string): string =
  ## A value from the embedded database's metadata table, or "" when it has
  ## no `key`. Keys include "EPSG.VERSION" (the EPSG dataset's version, such as
  ## "v12.029"), "EPSG.DATE" and "PROJ.VERSION".
  runnableExamples:
    let ctx = newProjContext()
    doAssert ctx.databaseMetadata("EPSG.VERSION").len > 0
  let c = ctx.state
  let v = proj_context_get_database_metadata(c.handle, key.cstring)
  c.clearLog()
  result = if v == nil: "" else: $v
