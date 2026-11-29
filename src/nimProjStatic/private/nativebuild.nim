# Finds, and when it is missing builds, the native PROJ libraries for the
# target, at compile time (native/build.sh does the work). Not part of the
# public API.
#
#   -d:nimProjStaticDir=DIR       use (and, when incomplete, build into) DIR
#   -d:nimProjStaticNoAutoBuild   never build: stop with a message instead

import std/[os, strutils]

const
  nimProjStaticDir {.strdefine.} = ""
  autoBuild* = not defined(nimProjStaticNoAutoBuild)

proc scriptCommand(script, flags, target, dir: string): string =
  result = "sh " & quoteShell(script) & flags & " " & target
  if dir.len > 0:
    result.add " " & quoteShell(dir)

proc lastValue(output, key: string): string =
  for line in output.splitLines:
    if line.startsWith(key):
      result = line[key.len .. ^1].strip

proc tailOf(output: string; lines = 40): string =
  let all = output.strip.splitLines
  all[max(0, all.len - lines) .. ^1].join("\n")

proc resolveNative*(script, target, version: string): tuple[dir, error: string] =
  ## The directory with the native build of PROJ `version` for `target`, built
  ## now when it is missing (and building is allowed); otherwise `error` says why not.
  let build = scriptCommand(script, " --quiet", target, nimProjStaticDir)
  let hint = "run `" & scriptCommand(script, "", target, nimProjStaticDir) &
    "` once (see the README), or compile without -d:nimProjStaticNoAutoBuild"
  var (output, code) = gorgeEx(scriptCommand(script, " --where", target, nimProjStaticDir))
  if code != 0:
    return ("", "nimProjStatic: the native build script cannot be used:\n" & tailOf(output))
  result.dir = lastValue(output, "nimProjStatic-dir:")
  if lastValue(output, "nimProjStatic-state:") != "complete":
    if not autoBuild:
      return ("", "nimProjStatic: no native PROJ build for " & target & " in " &
        result.dir & " (-d:nimProjStaticNoAutoBuild is set): " & hint)
    echo "nimProjStatic: building PROJ " & version & " (static, database embedded) for " &
      target & " into " & result.dir & ": a few minutes the first time; downloads " &
      "pinned sources (see docs/native-build.md); log: " & result.dir & "/../build-" &
      target & ".log"
    (output, code) = gorgeEx(build)
    if code != 0:
      return ("", "nimProjStatic: building the native PROJ failed. Needs: cmake (3.16+), " &
        "a C and a C++17 compiler, curl, and zig for Windows. The end of the build log:\n" &
        tailOf(output))
    result.dir = lastValue(output, "nimProjStatic-dir:")
  if result.dir.len == 0:
    return ("", "nimProjStatic: the native build script reported no directory:\n" &
      tailOf(output))
