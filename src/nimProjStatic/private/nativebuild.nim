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
  checkOnly* = defined(nimcheck) or defined(nimsuggest)
    ## `nim check` and nimsuggest (editors) never link, and the compiler makes
    ## `gorgeEx` return ("", 0) there without running anything.

proc conventionalDir(script, target: string): string =
  # Where build.sh puts the build by default: `build/<target>` in the package
  # root, which holds nimProjStatic.nimble (two folders above native/ where
  # Nimble installed the package, three in the repository).
  var root = script.parentDir.parentDir
  if not fileExists(root & "/nimProjStatic.nimble"):
    root = root.parentDir
  when nimProjStaticDir.len > 0:
    result = nimProjStaticDir
  else:
    result = root & "/build/" & target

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

proc completeIn(dir, script, version: string): bool =
  # dir holds a finished build of this script's recipe: what the script's
  # `complete_in` checks, read here without running a shell (a Windows host
  # with -d:nimProjStaticDir needs none).
  var recipe = ""
  for line in staticRead(script).splitLines:
    if line.startsWith("RECIPE="):
      recipe = line["RECIPE=".len .. ^1].strip
  if recipe.len == 0 or not fileExists(dir & "/BUILD-INFO"):
    return false
  let info = staticRead(dir & "/BUILD-INFO")
  result = ("\nrecipe=" & recipe & "\n") in "\n" & info and
    ("\nproj=" & version & "\n") in "\n" & info and "\ncomplete=yes" in info
  for f in ["/lib/libproj.a", "/lib/libtiff.a", "/lib/libz.a",
      "/lib/libsqlite3.a", "/include/proj.h"]:
    result = result and fileExists(dir & f)

proc resolveNative*(script, target, version: string): tuple[dir, error: string] =
  ## The directory with the native build of PROJ `version` for `target`, built
  ## now when it is missing (and building is allowed); otherwise `error` says why not.
  ## With -d:nimProjStaticDir and a finished build there, no shell is run.
  when nimProjStaticDir.len > 0:
    if completeIn(nimProjStaticDir, script, version):
      return (nimProjStaticDir, "")
  let build = scriptCommand(script, " --quiet", target, nimProjStaticDir)
  let hint = "run `" & scriptCommand(script, "", target, nimProjStaticDir) &
    "` once (see the README), or compile without -d:nimProjStaticNoAutoBuild"
  var (output, code) = gorgeEx(scriptCommand(script, " --where", target, nimProjStaticDir))
  when checkOnly:
    # The script did not run (see checkOnly): assume the conventional folder,
    # with no stamp check and no build, so that a check passes without one.
    if code == 0 and output.len == 0:
      return (conventionalDir(script, target), "")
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
