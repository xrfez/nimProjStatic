## Not on Windows: the native packer and its GNU tools run on Linux.
## Seen to fail with pack.sh absent, its argument check or tar mtime
## normalization removed, and its completeness refusal removed for a missing
## stamp or header. Also with the headers or the libraries copied with `*`
## instead of by name, with a failed copy of a header ignored, with a header
## taken out of pack.sh and of the list here, with include/ and lib/ copied
## whole with their modes (a read-only build), with the cleanup trap removed,
## with gzip writing to OUTFILE itself, and with PIPE taken out of its traps.
## The workflow: with `contents: write`, a tag trigger or a `gh release` step
## in native.yml, with `id-token: write` in the job `compare`, and with each
## condition of the job `attest` removed.

when defined(linux):
  import std/[assertions, os, osproc, posix, strutils, tempfiles]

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

    proc leftovers(): seq[string] =
      ## The temporary folders that a run of pack.sh did not remove.
      for path in walkPattern(tmp / ".nimProjStatic-pack.*"):
        result.add path

    defer:
      removeDir(tmp)

    block workflow: # native.yml packs in CI: it may attest, and never publish
      let
        yaml = readFile(repo / ".github" / "workflows" / "native.yml")
        attest = yaml.find("\n  attest:\n")
      doAssert attest >= 0, "native.yml has no job `attest`"
      for word in ["contents: write", "write-all", "gh release", "tags:"]:
        doAssert word notin yaml, "native.yml must not publish: it has `" & word & "`"
      doAssert ": write" notin yaml[0 ..< attest] and yaml.count(": write") == 2,
        "only the job `attest` of native.yml may write: id-token and attestations"
      for condition in [
        "!github.event.repository.private",
        "github.repository == 'xrfez/nimProjStatic'", "github.event_name == 'push'",
        "github.ref == 'refs/heads/devel'",
      ]:
        doAssert condition in yaml[attest .. ^1],
          "the job `attest` of native.yml must ask for " & condition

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
      # pack.sh and the list above name the files: build.sh may come to install more.
      for folder in ["include", "lib"]:
        for file in walkDir(linked / folder, relative = true):
          doAssert target / folder / file.path in members,
            "name " & folder & "/" & file.path & " in pack.sh and here"

    block reproducible:
      let (output, code) = pack(repo / "build", [target, explicit])
      doAssert code == 0, output
      doAssert run(["cmp", "-s", archive, explicit])[1] == 0,
        "repacking changed the archive bytes"

      copyDir(linked, copy)
      for stray in ["build.log", "lib/stray.o", "include/stray.h"]:
        writeFile(copy / stray, "not part of the package")
      for member in walkDirRec(copy, yieldFilter = {pcFile, pcDir}):
        discard ok(["touch", "-t", "203001020304.05", member])
      discard ok(["touch", "-t", "203001020304.05", copy])
      let (movedOutput, movedCode) = pack(root, [target, explicit])
      doAssert movedCode == 0, movedOutput
      doAssert run(["cmp", "-s", archive, explicit])[1] == 0,
        "stray files, moving or touching the build changed the archive bytes"

    block readOnly:
      # At a terminal, where rm asks an ordinary user (never root) before it removes a
      # read-only file. Root loses its right to write everywhere, or nothing is read-only.
      var command =
        @["env", "NIMPROJSTATIC_BUILD_ROOT=" & root, "sh", script, target, "ro.tar.gz"]
      if geteuid() == 0:
        command = @["setpriv", "--inh-caps=-all", "--bounding-set=-all"] & command
      discard ok(["chmod", "-R", "a-w", copy])
      let (output, code) =
        run(["script", "-qec", quoteShellCommand(command), "/dev/null"])
      discard ok(["chmod", "-R", "u+w", copy])
      doAssert code == 0, "a read-only build was not packed: " & output
      doAssert leftovers().len == 0, "a read-only build left " & $leftovers()
      doAssert run(["cmp", "-s", archive, "ro.tar.gz"])[1] == 0,
        "a read-only build changed the archive bytes"

    block failureHalfWay:
      let bin = tmp / "bin"
      createDir(bin)
      writeFile(bin / "gzip", "#!/bin/sh\nprintf 'half an archive'\nexit 1\n")
      setFilePermissions(bin / "gzip", {fpUserRead, fpUserExec})
      let (output, code) = run(
        [
          "env",
          "PATH=" & bin & ":" & getEnv("PATH"),
          "NIMPROJSTATIC_BUILD_ROOT=" & root,
          "sh",
          script,
          target,
          explicit,
        ]
      )
      doAssert code != 0, "a failed gzip passed: " & output
      doAssert run(["cmp", "-s", archive, explicit])[1] == 0,
        "a failed gzip changed the older archive"
      doAssert leftovers().len == 0, "a failed gzip left " & $leftovers()

    block readerGone: # as with `pack.sh TARGET | head -n 1`
      let bin = tmp / "silent"
      createDir(bin)
      # Without the hash, the size is the first thing written, by the shell itself.
      writeFile(bin / "sha256sum", "#!/bin/sh\n")
      setFilePermissions(bin / "sha256sum", {fpUserRead, fpUserExec})
      discard ok(
        [
          "env",
          "--default-signal=PIPE", # a parent may have it ignored
          "PATH=" & bin & ":" & getEnv("PATH"),
          "NIMPROJSTATIC_BUILD_ROOT=" & root,
          "sh",
          "-c",
          "sh \"$1\" \"$2\" piped.tar.gz | true",
          "sh",
          script,
          target,
        ]
      )
      doAssert run(["cmp", "-s", archive, "piped.tar.gz"])[1] == 0
      doAssert leftovers().len == 0, "a closed pipe left " & $leftovers()

    block incomplete:
      for member in ["BUILD-INFO", "include/proj.h"]:
        let path = copy / member
        moveFile(path, path & ".saved")
        let (output, code) = pack(root, [target, "incomplete.tar.gz"])
        doAssert code == 1 and "build is incomplete" in output,
          "missing " & member & " was not refused by the completeness check: " & output
        doAssert not fileExists(tmp / "incomplete.tar.gz")
        moveFile(path & ".saved", path)

    block missingFile: # one that build.sh --where does not ask for
      moveFile(copy / "include/zconf.h", tmp / "zconf.h")
      let (output, code) = pack(root, [target, "incomplete.tar.gz"])
      doAssert code != 0 and "zconf.h" in output,
        "a build without zconf.h was packed: " & output
      doAssert not fileExists(tmp / "incomplete.tar.gz")
      doAssert leftovers().len == 0, "a missing header left " & $leftovers()

  testPack()
