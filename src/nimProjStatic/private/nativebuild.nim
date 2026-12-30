# Finds or obtains the native PROJ libraries for the target at compile time
# (native/build.sh does the work, or native/fetch.nims on a Windows computer).
# Not part of the public API.
#
#   -d:nimProjStaticDir=DIR       use (and, when incomplete, build into) DIR,
#                                 an absolute path. On a Windows computer an
#                                 incomplete DIR is an error
#   -d:nimProjStaticNoAutoBuild   stop when there is no usable build
#   -d:nimProjStaticFromSource    require a build from the pinned sources
#
# The environment variable NIMPROJSTATIC_BUILD_ROOT, read by build.sh, must be
# absolute too in a compile.

import std/[os, strutils]

const
  nimProjStaticDir {.strdefine.} = ""
  NativeBuildGuide =
    "https://github.com/xrfez/nimProjStatic/blob/HEAD/docs/native-build.md"
  WindowsGuide =
    "https://github.com/xrfez/nimProjStatic/blob/HEAD/docs/guide/windows.md#on-windows"
  fromSource = defined(nimProjStaticFromSource)
  sourceFlag = if fromSource: " --from-source" else: ""
  autoBuild* = not defined(nimProjStaticNoAutoBuild)
  checkOnly* = defined(nimcheck) or defined(nimsuggest)
    ## `nim check` and nimsuggest (editors) never link, and the compiler makes
    ## `gorgeEx` return ("", 0) there without running anything.
  onWindows = getCurrentCompilerExe().endsWith(".exe")
    ## The computer that compiles is a Windows one, whatever the target is
    ## (`defined(windows)`). `buildOS` is known only to NimScript.
  RequiredFiles = [
    "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
    "include/proj.h", "include/geodesic.h",
  ]

proc conventionalDir(script, target: string): string =
  # Where build.sh puts the build by default: `build/<target>` in the package
  # root, which holds nimProjStatic.nimble (two folders above native/ where
  # Nimble installed the package, three in the repository).
  var root = script.parentDir.parentDir.parentDir
  if not fileExists(root & "/nimProjStatic.nimble"):
    root = root.parentDir
  when nimProjStaticDir.len > 0:
    result = nimProjStaticDir
  else:
    result = root & "/build/" & target

proc isAbsoluteDir(dir: string): bool =
  # `isAbsolute` follows the rules of the target, but DIR is on the machine that
  # compiles: a Windows path is accepted for a Linux target too.
  dir.isAbsolute or dir.startsWith(r"\\") or dir.substr(1, 2) in [":/", r":\"]

proc scriptCommand(script, flags, target, dir: string): string =
  result = "sh " & quoteShell(script) & flags & " " & target
  if dir.len > 0:
    result.add " " & quoteShell(dir)

proc lastValue(output, key: string): string =
  for line in output.splitLines:
    if line.startsWith(key):
      result = line[key.len .. ^1].strip

proc tailOf(output: string, lines = 40): string =
  let all = output.strip.splitLines
  all[max(0, all.len - lines) .. ^1].join("\n")

proc stampText(script, target: string): string =
  ## Reproduce build.sh's stamp_text from its literal pin assignments.
  ## Returns "" when a pin cannot be read.
  var pins = @["target", target]
  for line in staticRead(script).splitLines:
    for name in [
      "RECIPE", "PROJ_VERSION", "PROJ_SHA256", "SQLITE_VERSION", "SQLITE_SHA256",
      "ZLIB_VERSION", "ZLIB_SHA256", "TIFF_VERSION", "TIFF_SHA256",
    ]:
      if line.startsWith(name & "="):
        pins.add [name, line.substr(name.len + 1)]
  try:
    result =
      """
target=$target
recipe=$RECIPE
proj=$PROJ_VERSION
proj-sha256=$PROJ_SHA256
sqlite=$SQLITE_VERSION
sqlite-sha256=$SQLITE_SHA256
zlib=$ZLIB_VERSION
zlib-sha256=$ZLIB_SHA256
libtiff=$TIFF_VERSION
libtiff-sha256=$TIFF_SHA256
complete=yes
""" %
      pins
  except ValueError:
    result = ""

proc completeIn(dir, script, target: string): bool =
  ## Check the stamp, required files and requested build origin without a shell.
  let info = dir & "/BUILD-INFO"
  result = false
  if fileExists(info) and (not fromSource or not fileExists(dir & "/PREBUILT")):
    let stamp = stampText(script, target)
    result = stamp.len > 0 and staticRead(info) == stamp
    for f in RequiredFiles:
      result = result and fileExists(dir & "/" & f)

proc archiveSum(script, key: string): string =
  ## The SHA-256 in build.sh's table for `key`, or "" when it has no line.
  for line in staticRead(script).splitLines:
    let words = line.splitWhitespace
    if words.len > 2 and words[0] == key & ")" and words[1] == "echo":
      result = words[2]

proc fetchNative(
    script, target, version, buildRoot: string
): tuple[dir, error: string] =
  ## `resolveNative` on a Windows computer, when DIR is incomplete or not given. Runs
  ## no sh, also where there is one, and builds nothing: what cannot be downloaded is
  ## an error.
  if checkOnly: # no download either: see resolveNative
    return (conventionalDir(script, target), "")
  if target != "windows-x86_64":
    return (
      "",
      "nimProjStatic: on Windows there is no way to get the libraries for " & target &
        ". Build them on a computer of that kind and compile with " &
        "-d:nimProjStaticDir=DIR, an absolute path (see " & NativeBuildGuide & ")",
    )
  let
    stamp = stampText(script, target)
    recipe = lastValue(stamp, "recipe=")
    key = version & "-r" & recipe & "-" & target
    archive = "nimProjStatic-native-" & key & ".tar.gz"
    sum = archiveSum(script, key)
    byHand =
      "Build it on Linux or WSL with `sh build.sh" & sourceFlag & " " & target &
      "`, in the folder native of this version of the package, and compile with " &
      "-d:nimProjStaticDir=DIR, the absolute path of the finished folder on this " &
      "computer (see " & WindowsGuide & ")"
    missing = "nimProjStatic: no finished build of this recipe for " & target & " in "
  if nimProjStaticDir.len > 0:
    return ("", missing & nimProjStaticDir & ". " & byHand)
  var roots = @[buildRoot]
  if buildRoot.len == 0:
    roots = @[
      conventionalDir(script, target).parentDir,
      # For a package folder that cannot be written.
      getEnv("LOCALAPPDATA") & "/nimProjStatic/" & version,
    ]
  for root in roots:
    if completeIn(root & "/" & target, script, target):
      return (root & "/" & target, "")
  if fromSource:
    return (
      "",
      missing & roots[0] & " that was made from source, and Windows itself cannot " &
        "make one (-d:nimProjStaticFromSource is set). " & byHand,
    )
  if sum.len == 0:
    return (
      "",
      missing & roots[0] & ", and there is no archive of recipe " & recipe &
        " to download. " & byHand,
    )
  if not autoBuild:
    return (
      "",
      missing & roots[0] & " (-d:nimProjStaticNoAutoBuild is set): compile once " &
        "without it to download " & archive,
    )
  var urls =
    @["https://github.com/xrfez/nimProjStatic/releases/download/native/" & archive]
  let mirror = getEnv("NIMPROJSTATIC_MIRROR")
  if mirror.len > 0:
    urls.insert mirror.strip(leading = false, chars = {'/', '\\'}) & "/" & archive
  var (output, code) = ("", 3)
  for root in roots:
    if code == 3: # the folder before this one cannot be written
      echo "nimProjStatic: getting PROJ " & version & " (static, database embedded) for " &
        target & " into " & root & "/" & target & ": downloading " & archive &
        ", about 7 MB, checked by SHA-256 (see " & NativeBuildGuide & ")"
      var command = @[
        getCurrentCompilerExe(),
        "e",
        "--hints:off",
        # The user's configuration, and that of a project around the package, are
        # not for this script.
        "--skipUserCfg",
        "--skipParentCfg",
        script.parentDir & "/fetch.nims",
        root,
        target,
        archive,
        sum,
        stamp,
        RequiredFiles.join(" "),
      ]
      command.add urls
      for word in command.mitems:
        word = quoteShellWindows(word)
      (output, code) = gorgeEx(command.join(" "))
      result.dir = root & "/" & target
  if code != 0:
    return (
      "",
      "nimProjStatic: getting the native PROJ failed:\n" & tailOf(output) & "\n" & byHand,
    )
  if not completeIn(result.dir, script, target):
    return (
      "",
      "nimProjStatic: " & archive & " holds no finished build of this recipe. " & byHand,
    )

proc resolveNative*(script, target, version: string): tuple[dir, error: string] =
  ## The directory with the native build of PROJ `version` for `target`, obtained
  ## now if needed and allowed; otherwise `error` says why not.
  ## -d:nimProjStaticFromSource treats a build marked PREBUILT as unfinished.
  ## A relative -d:nimProjStaticDir or NIMPROJSTATIC_BUILD_ROOT is an error: no
  ## file is read and no script runs.
  ## With -d:nimProjStaticDir, check the whole stamp and required files without a
  ## shell first. For an incomplete build, the script decides (except during
  ## nim check). If the script cannot run, `error` also says the directory holds
  ## no finished build of this recipe for `target`.
  ## On a Windows computer native/fetch.nims validates the download before installing
  ## it into an available target folder. A stale target folder stops installation.
  # A compile runs the script from this folder, so it would take a relative root
  # from here. Run by hand, it takes it from where the user stands.
  let buildRoot = getEnv("NIMPROJSTATIC_BUILD_ROOT")
  if buildRoot.len > 0 and not isAbsoluteDir(buildRoot):
    return (
      "",
      "nimProjStatic: NIMPROJSTATIC_BUILD_ROOT=" & buildRoot &
        " is a relative path, and it must be absolute. In a shell write " &
        "NIMPROJSTATIC_BUILD_ROOT=\"$PWD/DIR\", in config.nims " &
        "putEnv(\"NIMPROJSTATIC_BUILD_ROOT\", thisDir() & \"/DIR\")",
    )
  when nimProjStaticDir.len > 0:
    if not isAbsoluteDir(nimProjStaticDir):
      # fileExists, staticRead and the script each start from another folder.
      return (
        "",
        "nimProjStatic: -d:nimProjStaticDir=" & nimProjStaticDir &
          " is a relative path, and it must be absolute. On the command line write " &
          "\"-d:nimProjStaticDir=$PWD/DIR\", in config.nims " &
          "switch(\"define\", \"nimProjStaticDir=\" & thisDir() & \"/DIR\")",
      )
    if completeIn(nimProjStaticDir, script, target):
      return (nimProjStaticDir, "")
  if onWindows:
    return fetchNative(script, target, version, buildRoot)
  let build = scriptCommand(script, " --quiet" & sourceFlag, target, nimProjStaticDir)
  var byHand = scriptCommand(script, sourceFlag, target, nimProjStaticDir)
  # Without DIR the script builds under the root, which the shell may not have
  # (config.nims can set it for the compiler alone).
  if buildRoot.len > 0 and nimProjStaticDir.len == 0:
    byHand = "NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(buildRoot) & " " & byHand
  let hint =
    "run `" & byHand & "` once (see " & NativeBuildGuide &
    "#running-it-yourself), or compile without -d:nimProjStaticNoAutoBuild"
  var (output, code) =
    gorgeEx(scriptCommand(script, " --where" & sourceFlag, target, nimProjStaticDir))
  when checkOnly:
    # The script did not run (see checkOnly): assume the conventional folder,
    # with no stamp check and no build, so that a check passes without one.
    if code == 0 and output.len == 0:
      return (conventionalDir(script, target), "")
  if code != 0:
    var msg =
      "nimProjStatic: the native build script cannot be used (see " & NativeBuildGuide &
      "):\n"
    when nimProjStaticDir.len > 0:
      msg.add nimProjStaticDir & " holds no finished build of this recipe for " & target &
        "\n"
    return ("", msg & tailOf(output))
  result.dir = lastValue(output, "nimProjStatic-dir:")
  if lastValue(output, "nimProjStatic-state:") != "complete":
    if not autoBuild:
      return (
        "",
        "nimProjStatic: no finished build of this recipe for " & target & " in " &
          result.dir & " (-d:nimProjStaticNoAutoBuild is set): " & hint,
      )
    let
      archive = lastValue(output, "nimProjStatic-archive:")
      sourceBuild = archive.startsWith("none ")
      action =
        if sourceBuild:
          "building from source " & archive.substr("none ".len) &
            ": a few minutes, needs CMake"
        else:
          "downloading " & archive & ", about 6 MB, checked by SHA-256"
    echo "nimProjStatic: getting PROJ " & version & " (static, database embedded) for " &
      target & " into " & result.dir & ": " & action & " (see " & NativeBuildGuide &
      "); log: " & lastValue(output, "nimProjStatic-log:")
    (output, code) = gorgeEx(build)
    if code != 0:
      let fallback = "== " & archive & " could not be downloaded: building from source"
      let needs =
        if sourceBuild or fallback in output:
          when defined(macosx):
            "Needs: CMake (3.22.1+, `brew install cmake` on macOS), a C and a C++17 compiler, curl or wget. "
          else:
            "Needs: CMake (3.22.1+), a C and a C++17 compiler, curl or wget, and zig for Windows. "
        else:
          ""
      return (
        "",
        "nimProjStatic: getting the native PROJ failed. " & needs & "See " &
          NativeBuildGuide & ". The end of the build log:\n" & tailOf(output),
      )
    result.dir = lastValue(output, "nimProjStatic-dir:")
  if result.dir.len == 0:
    return (
      "",
      "nimProjStatic: the native build script reported no directory:\n" & tailOf(output),
    )
