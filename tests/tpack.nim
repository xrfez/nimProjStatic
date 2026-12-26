## Not on Windows: the native packer and its GNU tools run on Linux.
## Seen to fail with pack.sh absent, its argument check or tar mtime
## normalization removed, and its completeness refusal removed for a missing
## stamp or header.

when defined(linux):
  import std/[assertions, os, osproc, strutils, tempfiles]

  proc testPack() =
    let
      repo = currentSourcePath().parentDir.parentDir
      native = repo / "src" / "nimProjStatic" / "native"
      script = native / "pack.sh"
      target = when defined(arm64): "linux-aarch64" else: "linux-x86_64"
      linked = repo / "build" / target
      tmp = createTempDir("tpack-", "")
      root = tmp / "other build"
      copy = root / target

    proc run(args: openArray[string]): (string, int) =
      result = execCmdEx(quoteShellCommand(args), workingDir = tmp)

    proc pack(buildRoot: string, args: openArray[string]): (string, int) =
      result =
        run(@["env", "NIMPROJSTATIC_BUILD_ROOT=" & buildRoot, "sh", script] & @args)

    proc ok(args: openArray[string]): string =
      let (output, code) = run(args)
      doAssert code == 0, output
      result = output.strip()

    defer:
      removeDir(tmp)

    block usage:
      for args in [@[], @[""], @[target, "out", "extra"]]:
        let (output, code) = pack(root, args)
        doAssert code == 2 and output.startsWith("usage:"),
          "invalid arguments accepted: " & output

    var version, recipe: string
    for line in lines(linked / "BUILD-INFO"):
      if line.startsWith("proj="):
        version = line.substr("proj=".len)
      elif line.startsWith("recipe="):
        recipe = line.substr("recipe=".len)
    let
      archive =
        "nimProjStatic-native-" & version & "-r" & recipe & "-" & target & ".tar.gz"
      explicit = "another archive.tar.gz"

    block contents:
      let (output, code) = pack(repo / "build", [target])
      doAssert code == 0, output
      doAssert ok(["sha256sum", archive]) in output, "archive hash missing from output"
      doAssert $getFileSize(tmp / archive) & " bytes" in output,
        "archive size missing from output"
      let members = ok(["tar", "-tzf", archive]).splitLines()
      doAssert members ==
        @[
          target & "/",
          target / "BUILD-INFO",
          target / "LICENSE",
          target / "THIRD-PARTY.md",
          target & "/include/",
          target / "include/geodesic.h",
          target / "include/proj.h",
          target / "include/proj_constants.h",
          target / "include/proj_experimental.h",
          target / "include/sqlite3.h",
          target / "include/sqlite3ext.h",
          target / "include/zconf.h",
          target / "include/zlib.h",
          target & "/lib/",
          target / "lib/libproj.a",
          target / "lib/libsqlite3.a",
          target / "lib/libtiff.a",
          target / "lib/libz.a",
        ], "archive members differ: " & $members
      for name in ["LICENSE", "THIRD-PARTY.md"]:
        doAssert ok(["tar", "-xOzf", archive, target / name]) ==
          readFile(repo / name).strip(), name & " differs from the repository copy"

    block reproducible:
      let (output, code) = pack(repo / "build", [target, explicit])
      doAssert code == 0, output
      doAssert run(["cmp", "-s", archive, explicit])[1] == 0,
        "repacking changed the archive bytes"

      copyDir(linked, copy)
      writeFile(copy / "build.log", "not part of the package")
      for member in walkDirRec(copy, yieldFilter = {pcFile, pcDir}):
        discard ok(["touch", "-t", "203001020304.05", member])
      discard ok(["touch", "-t", "203001020304.05", copy])
      let (movedOutput, movedCode) = pack(root, [target, explicit])
      doAssert movedCode == 0, movedOutput
      doAssert run(["cmp", "-s", archive, explicit])[1] == 0,
        "moving and touching the build changed the archive bytes"

    block incomplete:
      for member in ["BUILD-INFO", "include/proj.h"]:
        let path = copy / member
        moveFile(path, path & ".saved")
        let (output, code) = pack(root, [target, "incomplete.tar.gz"])
        doAssert code == 1 and "build is incomplete" in output,
          "missing " & member & " was not refused by the completeness check: " & output
        doAssert not fileExists(tmp / "incomplete.tar.gz")
        moveFile(path & ".saved", path)

  testPack()
