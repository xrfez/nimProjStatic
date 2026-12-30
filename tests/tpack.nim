## Not on Windows: these tests use Linux tools to exercise the native packer.
## Seen to fail when pack.sh accepted a second argument, with its argument check
## or tar mtime normalization removed, and with its completeness refusal removed
## for a missing stamp or header. Also with tar allowed to recurse, a missing
## header ignored, a header taken out of the file list here and in pack.sh, or
## stray headers or libraries packed with the named files.
## The workflow: with `contents: write`, a tag trigger or a `gh release` step
## in native.yml, with `id-token: write` in the job `compare`, and with each
## condition of the job `attest` removed, and with a version name in place of the
## checksum of an action or of the image, and with `ug-s` removed from pack.sh's
## --mode (setgid folders).
## Seen to fail when a native.yml build command omits `--from-source`.
## Seen to fail without the Windows directives, thread-local storage or symbol refusal.
## The names the Windows archives ask for: seen to fail without the refusal, without
## `__imp_` taken off, and with Zig's lists, the archives' own names or the short list
## left out of the known ones, and with the refusal of an empty list left out for either.
## Seen to fail with the checkout's old build selected despite a build-root override.
## The Darwin pack fails without the GNU tar selection, the refusal when no
## GNU tar exists, or the shasum fallback.

when defined(linux):
  import std/[assertions, os, osproc, strutils, tempfiles]

  proc testPack() =
    let
      repo = currentSourcePath().parentDir.parentDir
      native = repo / "src" / "nimProjStatic" / "native"
      script = native / "pack.sh"
      target = when defined(arm64): "linux-aarch64" else: "linux-x86_64"
      buildRootOverride = getEnv("NIMPROJSTATIC_BUILD_ROOT")
      nativeRoot =
        if buildRootOverride.len > 0:
          buildRootOverride
        else:
          repo / "build"
      built = nativeRoot / target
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

    block workflow: # native.yml packs in CI: it may attest, and never publish
      let
        yaml = readFile(repo / ".github" / "workflows" / "native.yml")
        attest = yaml.find("\n  attest:\n")
      doAssert attest >= 0, "native.yml has no job `attest`"
      doAssert yaml.count("build.sh") == 2 and
        yaml.count("sh \"$native/build.sh\" --from-source \"$TARGET\"\n") == 2,
        "both native.yml build jobs must call build.sh with --from-source"
      for command in [
        "llvm-objdump --section-headers lib/libproj.a",
        "llvm-readobj --relocs lib/libproj.a",
        "llvm-nm --defined-only --format=posix lib/libproj.a",
      ]:
        doAssert command in yaml, "native.yml must run " & command
      for diagnostic in [
        "libproj.a contains linker directives",
        "libproj.a contains native thread-local storage",
        "libproj.a defines unprefixed C++ or unwinder symbols",
      ]:
        doAssert diagnostic in yaml,
          "native.yml must refuse the archive when " & diagnostic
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
      for line in yaml.splitLines:
        for (key, prefix, digits) in [
          ("uses:", "@", 40), ("container:", "@sha256:", 64)
        ]:
          if key in line:
            let
              at = line.find(prefix)
              pin = line.substr(at + prefix.len).split(' ')[0]
            doAssert at >= 0 and pin.len == digits and pin.allCharsInSet(HexDigits),
              "native.yml names a tool without its checksum: " & line.strip

    block foreignNames: # what native.yml lets the Windows archives ask for
      const
        start = "      - name: Inspect the Windows archive\n"
        run = "        run: |\n"
      let
        yaml = readFile(repo / ".github" / "workflows" / "native.yml")
        step = yaml.substr(yaml.find(start) + start.len)
        body =
          step.substr(step.find(run) + run.len, step.find("\n      - ")).unindent(10)
        tools = tmp / "windows tools"
        lists = tools / "libc/mingw/lib-common"
      createDir(lists)
      createDir(tmp / "build-1/windows-x86_64")
      writeFile(
        lists / "api-ms-win-crt-stdio.def", "EXPORTS\n_errno\nclose == _close\n"
      )
      writeFile(lists / "kernel32.def.in", "EXPORTS\nSleep\n")
      writeFile(lists / "shell32.def", "EXPORTS\nSHGetFolderPathW\n")
      for (name, script) in {
        "llvm-objdump": "",
        "llvm-readobj": "",
        "llvm-nm": """
case $1 in
  --defined-only) echo 'proj_info T 0 0' ;;
  *) [ -z "$WANTED" ] || printf '%s U 0 0\n' proj_info snprintf "$WANTED" ;;
esac""",
        "zig": """
case $1 in
  env) echo "    .lib_dir = \"$TOOLS\"," ;;
  cc) for file; do :; done; cat "$file" ;;
esac""",
      }:
        writeFile(tools / name, "#!/bin/sh\n" & script & "\n")
        setFilePermissions(tools / name, {fpUserRead, fpUserWrite, fpUserExec})

      proc inspect(body, wanted: string): (string, int) =
        writeFile(tools / "step", body)
        result = run(
          [
            "env",
            "PATH=" & tools & ":" & getEnv("PATH"),
            "TOOLS=" & tools,
            "WANTED=" & wanted,
            "GITHUB_WORKSPACE=" & tmp,
            "COPY=1",
            "sh",
            "-e",
            tools / "step",
          ]
        )

      for (wanted, refused) in {
        "__imp__errno": false,
        "close": false,
        "Sleep": false,
        "__imp_SHGetFolderPathW": false,
        "sscanf": true,
        "__imp_sscanf": true,
      }:
        let (output, code) = inspect(body, wanted)
        doAssert code == ord(refused) and
          ("ask for names that neither Windows nor ucrt exports" in output) == refused,
          wanted & ": exit " & $code & ", " & output

      const undefined = "llvm-nm --undefined-only"
      doAssert body.count(undefined) == 1
      for (list, script, wanted) in [
        ("wanted", body, ""),
        ("known", body.replace(undefined, ": > known\n" & undefined), "close"),
      ]:
        let (output, code) = inspect(script, wanted)
        doAssert code == 1 and "the list of " & list & " names is empty" in output,
          list & " empty: exit " & $code & ", " & output

    block usage:
      for args in [@[], @[""], @[target, "out"]]:
        let (output, code) = pack(root, args)
        doAssert code == 2 and output.startsWith("usage:"),
          "invalid arguments accepted: " & output

    var version, recipe: string
    for line in lines(built / "BUILD-INFO"):
      if line.startsWith("proj="):
        version = line.substr("proj=".len)
      elif line.startsWith("recipe="):
        recipe = line.substr("recipe=".len)
    let archive =
      "nimProjStatic-native-" & version & "-r" & recipe & "-" & target & ".tar.gz"

    block contents:
      let (output, code) = pack(nativeRoot, [target])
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
        for file in walkDir(built / folder, relative = true):
          doAssert target / folder / file.path in members,
            "name " & folder & "/" & file.path & " in pack.sh and here"

    block reproducible:
      let first = "first.tar.gz"
      moveFile(tmp / archive, tmp / first)
      let (output, code) = pack(nativeRoot, [target])
      doAssert code == 0, output
      doAssert run(["cmp", "-s", archive, first])[1] == 0,
        "repacking changed the archive bytes"

      removeFile(tmp / archive)
      copyDir(built, copy)
      for stray in ["build.log", "lib/stray.o", "include/stray.h"]:
        writeFile(copy / stray, "not part of the package")
      for member in walkDirRec(copy, yieldFilter = {pcFile, pcDir}):
        discard ok(["touch", "-t", "203001020304.05", member])
      discard ok(["touch", "-t", "203001020304.05", copy])
      discard ok(["chmod", "g+s", copy, copy / "include", copy / "lib"])
      discard ok(["chmod", "-R", "a-w", copy])
      let (movedOutput, movedCode) = pack(root, [target])
      discard ok(["chmod", "-R", "u+w", copy])
      doAssert movedCode == 0, movedOutput
      doAssert run(["cmp", "-s", archive, first])[1] == 0,
        "packing a touched, read-only, setgid copy with stray files changed the archive bytes"

    block incomplete:
      for member in ["BUILD-INFO", "include/proj.h"]:
        let path = copy / member
        moveFile(path, path & ".saved")
        let (output, code) = pack(root, [target])
        doAssert code == 1 and "build is incomplete" in output,
          "missing " & member & " was not refused by the completeness check: " & output
        moveFile(path & ".saved", path)

    block missingFile: # one that build.sh --where does not ask for
      moveFile(copy / "include/zconf.h", tmp / "zconf.h")
      let (output, code) = pack(root, [target])
      doAssert code != 0 and "zconf.h" in output,
        "a build without zconf.h was packed: " & output

    block macos:
      let
        mac = "macos-aarch64"
        macArchive = archive.replace(target, mac)
        macDir = root / mac
        tools = tmp / "tools"
      copyDir(built, macDir)
      let stamp = macDir / "BUILD-INFO"
      writeFile(stamp, readFile(stamp).replace(target, mac))
      createDir(tools)
      for name in ["sh", "dirname", "mkdir", "cat", "sed", "grep", "gzip", "wc"]:
        createSymlink(findExe(name), tools / name)

      proc standIn(name, body: string) =
        let path = tools / name
        writeFile(path, "#!/bin/sh\n" & body & "\n")
        setFilePermissions(path, {fpUserRead, fpUserWrite, fpUserExec})

      standIn("uname", "case $1 in -s) echo Darwin ;; -m) echo arm64 ;; esac")
      standIn("tar", "[ \"$1\" = --version ] && echo 'bsdtar 3.7.7'")
      # Check the Darwin invocation and use the real checksum tool outside PATH.
      standIn(
        "shasum",
        "[ \"$*\" = '-a 256 -- " & macArchive & "' ] || exit 2\n" & "exec " &
          quoteShell(findExe("sha256sum")) & " -- \"$4\"",
      )
      let command =
        @["env", "PATH=" & tools, "NIMPROJSTATIC_BUILD_ROOT=" & root, "sh", script, mac]
      let (refusal, refused) = run(command)
      doAssert refused != 0 and "GNU tar" in refusal and "gtar" in refusal, refusal
      standIn("gtar", "exec " & quoteShell(findExe("tar")) & " \"$@\"")
      let (output, code) = run(command)
      doAssert code == 0, output
      doAssert ok(["sha256sum", macArchive]) in output, output
      doAssert ok(["tar", "-tzf", macArchive]).startsWith(mac & "/\n"), output

  testPack()
