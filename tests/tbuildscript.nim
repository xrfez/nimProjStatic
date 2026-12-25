# native/build.sh, without building: where it looks, its lock, and its
# downloads (from a local copy of the sources, never the network). Linux
# only: the script runs on Linux hosts.

import std/[os, osproc, strtabs, strutils, tempfiles, unittest]
import fixtures

when defined(linux):
  from std/posix import geteuid

  const NativeBuildGuide =
    "https://github.com/xrfez/nimProjStatic/blob/HEAD/docs/native-build.md"

  let
    script = testsDir.parentDir / "src" / "nimProjStatic" / "native" / "build.sh"
    target = when defined(arm64): "linux-aarch64" else: "linux-x86_64"

  proc run(args: string, env = "", dir = ""): (string, int) =
    # The script, with env ("NAME=value ..." in front) and from dir.
    let cd =
      if dir.len > 0:
        "cd " & quoteShell(dir) & " && "
      else:
        ""
    execCmdEx(cd & env & " sh " & quoteShell(script) & " " & args)

  proc value(output, key: string): string =
    for line in output.splitLines:
      if line.startsWith(key):
        result = line[key.len .. ^1].strip

  # The sources of the package's build folder (downloaded by its build).
  let (whereOut, _) = run("--where " & target)
  let sources = whereOut.value("nimProjStatic-dir:").parentDir / "downloads"

  proc startOf(pid: int): string =
    # As the script reads it: field 22 of /proc/PID/stat.
    let stat = readFile("/proc/" & $pid & "/stat")
    stat[stat.rfind(") ") + 2 .. ^1].splitWhitespace[19]

  proc sideBySide(commands: openArray[string], dir: string): seq[(string, int)] =
    # The output and exit code of each command, run by /bin/sh. At most four
    # run at once: other tests run beside this one.
    var
      wrapped: seq[string]
      codes = newSeq[int](commands.len)
    for i, command in commands:
      wrapped.add "{ " & command & "; } > " & quoteShell(dir / ("output" & $i)) & " 2>&1"
    discard execProcesses(
      wrapped,
      n = 4,
      afterRunEvent = proc(i: int, p: Process) =
        codes[i] = p.peekExitCode,
    )
    for i, code in codes:
      result.add (readFile(dir / ("output" & $i)), code)

suite "the native build script":
  when defined(linux):
    test "a complete build in a read-only package is used":
      let pkg = createTempDir("nimProjStatic-", "-pkg")
      try:
        createDir(pkg / "src" / "nimProjStatic" / "native")
        copyFile(script, pkg / "src" / "nimProjStatic" / "native" / "build.sh")
        writeFile(pkg / "nimProjStatic.nimble", "")
        let b = pkg / "build" / target
        createDir(b / "lib")
        createDir(b / "include")
        writeFile(b / "BUILD-INFO", run("--stamp " & target)[0])
        for f in [
          "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
          "include/proj.h",
        ]:
          writeFile(b / f, "")
        discard execCmdEx("chmod -R a-w " & quoteShell(pkg / "build"))
        let (o, code) = execCmdEx(
          "XDG_CACHE_HOME=" & quoteShell(pkg / "cache") & " sh " &
            quoteShell(pkg / "src" / "nimProjStatic" / "native" / "build.sh") &
            " --where " & target
        )
        check code == 0
        check o.value("nimProjStatic-dir:") == b
        check o.value("nimProjStatic-state:") == "complete"
      finally:
        discard execCmdEx("chmod -R u+w " & quoteShell(pkg))
        removeDir(pkg)

    test "a lock whose build is gone is removed":
      for owner in ["999999 1", $getCurrentProcessId() & " 1", ""]:
        let root = createTempDir("nimProjStatic-", "-root")
        try:
          createDir(root / "build.lock")
          if owner.len > 0:
            writeFile(root / "build.lock" / "owner", owner)
          else: # never written: removed when old
            discard
              execCmdEx("touch -d '10 minutes ago' " & quoteShell(root / "build.lock"))
          let (o, code) = run(
            "--download " & target,
            "NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(root) & " NIMPROJSTATIC_MIRROR=" &
              quoteShell(sources),
          )
          checkpoint o
          check code == 0
          check "removing the lock" in o
          check not dirExists(root / "build.lock")
          check fileExists(root / "downloads" / "proj-9.9.0.tar.gz")
        finally:
          removeDir(root)

    test "a live lock is waited for":
      let root = createTempDir("nimProjStatic-", "-root")
      try:
        createDir(root / "build.lock")
        let me = getCurrentProcessId()
        writeFile(root / "build.lock" / "owner", $me & " " & startOf(me))
        let p = startProcess(
          "sh",
          args = [script, "--download", target],
          env = newStringTable(
            {
              "NIMPROJSTATIC_BUILD_ROOT": root,
              "NIMPROJSTATIC_MIRROR": sources,
              "PATH": getEnv("PATH"),
            }
          ),
          options = {poStdErrToStdOut, poUsePath},
        )
        sleep(3000)
        check p.running # waiting
        check dirExists(root / "build.lock")
        removeDir(root / "build.lock")
        check p.waitForExit() == 0
        check fileExists(root / "downloads" / "tiff-4.7.1.tar.gz")
        p.close()
      finally:
        removeDir(root)

    # Seen to fail with build.sh's "neither curl nor wget" exit removed, with
    # dirname left out of the list below, and with a tool in it that no host has.
    test "wget without curl, and neither":
      let tools = createTempDir("nimProjStatic-", "-bin")
      let root = createTempDir("nimProjStatic-", "-root")
      try:
        # Only what the script and the stand-in wget below run: neither curl
        # nor wget among them.
        var missing: seq[string]
        for name in [
          "sh", "dirname", "uname", "mkdir", "sed", "cut", "getconf", "sha256sum", "cp",
          "basename", "mv", "rm",
        ]:
          let exe = findExe(name, followSymlinks = false)
          if exe.len > 0:
            createSymlink(exe, tools / name)
          else:
            missing.add name
        check missing == newSeq[string]()
        let env =
          "PATH=" & quoteShell(tools) & " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(root) &
          " NIMPROJSTATIC_MIRROR=http://mirror.invalid"
        let (none, code0) = run("--download " & target, env)
        checkpoint none
        check code0 != 0 and "neither curl nor wget" in none
        check "not found" notin none # a tool left out of the list above
        writeFile(
          tools / "wget",
          "#!/bin/sh\n" & "for a; do last=$a; done\n" &
            "while [ $# -gt 1 ]; do [ \"$1\" = -O ] && out=$2; shift; done\n" & "cp \"" &
            sources & "/$(basename \"$last\")\" \"$out\"\n",
        )
        setFilePermissions(tools / "wget", {fpUserRead, fpUserWrite, fpUserExec})
        let (o, code) = run("--download " & target, env)
        checkpoint o
        check code == 0
        check "not found" notin o
        check fileExists(root / "downloads" / "zlib-1.3.1.tar.gz")
      finally:
        removeDir(tools)
        removeDir(root)

    test "curl retries every error where it can":
      let tools = createTempDir("nimProjStatic-", "-bin")
      try:
        for (version, retryAll) in [
          ("7.68.0", false), ("7.71.0", true), ("8.5.0", true)
        ]:
          let root = createTempDir("nimProjStatic-", "-root")
          # A curl of that version that records its options and copies.
          writeFile(
            tools / "curl",
            "#!/bin/sh\n" & "if [ \"$1\" = --version ]; then echo 'curl " & version &
              " (x)'; exit 0; fi\n" & "echo \"$*\" >> " & quoteShell(root / "args") &
              "\n" & "for a; do last=$a; done\n" &
              "while [ $# -gt 1 ]; do [ \"$1\" = -o ] && out=$2; shift; done\n" & "cp \"" &
              sources & "/$(basename \"$last\")\" \"$out\"\n",
          )
          setFilePermissions(tools / "curl", {fpUserRead, fpUserWrite, fpUserExec})
          let (o, code) = run(
            "--download " & target,
            "PATH=" & quoteShell(tools) & ":" & quoteShell(getEnv("PATH")) &
              " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(root) &
              " NIMPROJSTATIC_MIRROR=http://mirror.invalid",
          )
          checkpoint o
          check code == 0
          let args = readFile(root / "args")
          check ("--retry-all-errors" in args) == retryAll
          check "--speed-limit 1024 --speed-time 60" in args
          removeDir(root)
      finally:
        removeDir(tools)

    # Seen to fail with resolveNative's old DIR/../build-TARGET.log expression.
    # Seen to fail with the relative guide path or the guide omitted from the build error.
    # Seen to fail with the root skip disabled: the cache log was missing and the
    # compiler named the package log instead.
    test "the compiler names the log written by a first build":
      const version = "9.9.0"
      let tmp = createTempDir("nimProjStatic-", "-log")
      try:
        let tools = tmp / "bin"
        createDir(tools)
        for name in ["cmake", "cc", "c++", "curl", "wget"]:
          let tool = tools / name
          writeFile(tool, "#!/bin/sh\nexit 1\n")
          setFilePermissions(tool, {fpUserRead, fpUserWrite, fpUserExec})
        # Each case has a package of its own, so that they can run side by side.
        var kinds = @["default", "override", "custom root"]
        if geteuid() == 0:
          echo "Skipping the read-only package cache case as root"
        else:
          kinds.add "cache"
        var
          commands: seq[string]
          logs: seq[string]
        for kind in kinds:
          let
            dir = tmp / kind
            pkg = dir / "package"
            copiedScript = pkg / "nimProjStatic" / "native" / "build.sh"
            program = dir / "p.nim"
            cacheHome = dir / "xdg-cache"
          createDir(copiedScript.parentDir)
          copyFile(script, copiedScript)
          writeFile(pkg / "nimProjStatic.nimble", "")
          writeFile(
            program,
            "import nimProjStatic/private/nativebuild\n" &
              "const native = resolveNative(" & copiedScript.escape & ", " &
              target.escape & ", " & version.escape & ")\n" & "{.error: native.error.}\n",
          )
          var
            buildRoot, outDir: string
            root = pkg / "build"
          case kind
          of "override":
            outDir = pkg / "separate output" / target
          of "custom root":
            buildRoot = pkg / "custom root"
            root = buildRoot
          of "cache":
            root = cacheHome / "nimProjStatic" / version
          else:
            discard
          createDir(root)
          # Stop build.sh just after it opens the log, before fetching any sources.
          writeFile(root / "downloads", "")
          if kind == "cache":
            discard execCmdEx("chmod -R a-w " & quoteShell(pkg))
          let flags =
            if outDir.len == 0:
              ""
            else:
              "-d:nimProjStaticDir=" & quoteShell(outDir)
          commands.add "PATH=" & quoteShell(tools) & ":\"$PATH\" CC=cc CXX=c++ " &
            "XDG_CACHE_HOME=" & quoteShell(cacheHome) & " NIMPROJSTATIC_BUILD_ROOT=" &
            quoteShell(buildRoot) & " " & quoteShell(getCurrentCompilerExe()) &
            " c --compileOnly --skipParentCfg --hints:off --nimcache:" &
            quoteShell(dir / "nimcache") & " --path:" &
            quoteShell(testsDir.parentDir / "src") & " " & flags & " " &
            quoteShell(program)
          logs.add root / ("build-" & target & ".log")
        for i, (output, code) in sideBySide(commands, tmp):
          let log = logs[i]
          checkpoint kinds[i] & ": " & output
          check code != 0
          check fileExists(log)
          check "; log: " & log & "\n" in output
          check "pinned sources (see " & NativeBuildGuide & "); log: " in output
          check "for Windows. See " & NativeBuildGuide & ". The end of the build log:" in
            output
      finally:
        discard execCmdEx("chmod -R u+w " & quoteShell(tmp))
        removeDir(tmp)

    # Seen to fail with the README reference in the Windows compiler diagnostic.
    test "Windows without the zig compiler points to the Windows guide":
      let tmp = createTempDir("nimProjStatic-", "-windows-guide")
      try:
        let program = tmp / "p.nim"
        writeFile(program, "import nimProjStatic\n")
        let (output, code) = execCmdEx(
          quoteShell(getCurrentCompilerExe()) &
            " c --compileOnly --skipParentCfg --hints:off --os:windows --cpu:amd64 " &
            "--cc:gcc -d:nimProjStaticNoAutoBuild --nimcache:" &
            quoteShell(tmp / "cache") & " --path:" &
            quoteShell(testsDir.parentDir / "src") & " " & quoteShell(program)
        )
        checkpoint output
        check code != 0
        check "compile with zig cc as the C compiler (see " &
          "https://github.com/xrfez/nimProjStatic/blob/HEAD/docs/guide/windows.md)" in
          output
      finally:
        removeDir(tmp)

    # Seen to fail with the whole-stamp comparison replaced by true in completeIn:
    # a stale target compiled (code != 0 failed).
    # Seen to fail with a second completeIn check after --where in resolveNative:
    # the override with a missing final LF failed to compile.
    # Seen to fail with the checkOnly branch disabled: nim check refused a stale stamp.
    # Seen to fail after removing each required file from completeIn in turn:
    # the compile succeeded with just that file missing.
    # Seen to fail with the Windows guide in the no-auto-build diagnostic.
    test "the compile-time stamp matches --stamp for each target":
      let tmp = createTempDir("nimProjStatic-", "-stamp")
      try:
        let
          finished = tmp / "finished"
          requiredFiles = [
            "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
            "include/proj.h",
          ]
        createDir(tmp / "bin")
        let sh = tmp / "bin" / "sh"
        writeFile(
          sh,
          """
#!/bin/sh
printf '%s\n' "$2" >> "$STAMP_CALLS"
case "$2" in
  --where) exec /bin/sh "$@" ;;
  --quiet) cp "$STAMP_FINISHED" "$4/BUILD-INFO" && exec /bin/sh "$1" --where "$3" "$4" ;;
  *) exit 2 ;;
esac
""",
        )
        setFilePermissions(sh, {fpUserRead, fpUserWrite, fpUserExec})
        let program = tmp / "p.nim"
        writeFile(program, "import nimProjStatic\n")

        let (stamp, stampCode) = run("--stamp " & target)
        require stampCode == 0
        let (windowsStamp, windowsCode) = run("--stamp windows-x86_64")
        require windowsCode == 0
        writeFile(finished, stamp)

        # One compile each, with a build folder, a nimcache and a calls file of
        # its own, all side by side.
        type Case = object
          name, info, missing, flags, action: string
          override, fails: bool
          calls: string # the modes the script ran in; "" when it did not run
          says: seq[string]

        var cases: seq[Case]
        proc add(
            name, info: string,
            override = true,
            flags = " -d:nimProjStaticNoAutoBuild",
            action = "c --compileOnly",
            fails = false,
            calls = "--where\n",
            missing = "",
            says = newSeq[string](),
        ) =
          cases.add Case(
            name: name,
            info: info,
            missing: missing,
            flags: flags,
            action: action,
            override: override,
            fails: fails,
            calls: calls,
            says: says,
          )

        proc folder(name: string): string =
          tmp / name / target

        add("target stamp", stamp, calls = "")
        add(
          "windows stamp",
          windowsStamp,
          flags = " -d:nimProjStaticNoAutoBuild --os:windows --cpu:amd64 --cc:clang",
          calls = "",
        )
        let missingLf = stamp.substr(0, stamp.len - 2)
        # With or without an override, --where accepts a missing final LF.
        add("no final LF", missingLf, override = false)
        add("override without final LF", missingLf)
        for (name, stale) in [
          ("target", stamp.replace("target=" & target, "target=windows-x86_64")),
          ("sqlite", stamp.replace("sqlite=" & stamp.value("sqlite="), "sqlite=3.50.0")),
          (
            "sqlite-sha256",
            stamp.replace(stamp.value("sqlite-sha256="), repeat('0', 64)),
          ),
          ("completion", stamp.replace("complete=yes", "complete=yesterday")),
          ("CRLF", stamp.replace("\n", "\r\n")),
        ]:
          add(
            "stale " & name,
            stale,
            fails = true,
            says = @[
              "run `sh " & quoteShell(script) & " " & target & " " &
                quoteShell(folder("stale " & name)) & "`",
              "once (see https://github.com/xrfez/nimProjStatic/blob/HEAD/docs/" &
                "native-build.md#running-it-yourself)",
            ],
          )
        let crlf = stamp.replace("\n", "\r\n")
        add("nim check with stale stamp", crlf, action = "check", calls = "")
        add("rebuild", crlf, flags = "", calls = "--where\n--quiet\n")
        for f in requiredFiles:
          add("missing " & f.extractFilename, stamp, fails = true, missing = f)
        add("no BUILD-INFO", "", fails = true, says = @["no native PROJ build"])

        var commands: seq[string]
        for c in cases:
          let
            dir = tmp / c.name
            b = folder(c.name)
          createDir(b / "lib")
          createDir(b / "include")
          for f in requiredFiles:
            if f != c.missing:
              writeFile(b / f, "")
          if c.info.len > 0:
            writeFile(b / "BUILD-INFO", c.info)
          let override =
            if c.override:
              " -d:nimProjStaticDir=" & quoteShell(b)
            else:
              ""
          commands.add "PATH=" & quoteShell(tmp / "bin") & ":\"$PATH\" STAMP_CALLS=" &
            quoteShell(dir / "calls") & " STAMP_FINISHED=" & quoteShell(finished) &
            " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(dir) & " " &
            quoteShell(getCurrentCompilerExe()) & " " & c.action &
            " --skipParentCfg --hints:off --nimcache:" & quoteShell(dir / "cache") &
            " --path:" & quoteShell(testsDir.parentDir / "src") & override & c.flags &
            " " & quoteShell(program)

        for i, (output, code) in sideBySide(commands, tmp):
          let
            c = cases[i]
            calls = tmp / c.name / "calls"
          checkpoint c.name & ": " & output
          check (code != 0) == c.fails
          for text in c.says:
            check text in output
          if c.calls.len == 0:
            check not fileExists(calls)
          else:
            check fileExists(calls) and readFile(calls) == c.calls
      finally:
        removeDir(tmp)

    # Seen to fail with the unfinished-build sentence absent from the no-sh error
    # (nativebuild.nim, the code != 0 branch when DIR is set).
    # Seen to fail with that sentence unconditional: it appeared without an override.
    # Seen to fail with the guide omitted from the script error, with and without DIR.
    test "no sh on PATH names the unfinished build":
      let tmp = createTempDir("nimProjStatic-", "-nosh")
      try:
        let
          b = tmp / target
          tools = tmp / "bin"
        createDir(b)
        createDir(tools) # left empty: no sh, and nothing else either
        let program = tmp / "p.nim"
        writeFile(program, "import nimProjStatic\n")
        proc compile(cache, flags: string): string =
          "PATH=" & quoteShell(tools) & " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(tmp) &
            " " & quoteShell(getCurrentCompilerExe()) &
            " c --compileOnly --skipParentCfg --hints:off --nimcache:" &
            quoteShell(tmp / cache) & " --path:" & quoteShell(
            testsDir.parentDir / "src"
          ) & flags & " " & quoteShell(program)

        let results = sideBySide(
          [
            compile("cache", " -d:nimProjStaticDir=" & quoteShell(b)),
            compile("default cache", ""),
          ],
          tmp,
        )
        let (output, code) = results[0]
        checkpoint output
        check code != 0
        check "the native build script cannot be used" in output
        check "the native build script cannot be used (see " & NativeBuildGuide & "):" in
          output
        check b & " holds no finished build of this recipe for " & target in output

        let (defaultOutput, defaultCode) = results[1]
        checkpoint defaultOutput
        check defaultCode != 0
        check "the native build script cannot be used" in defaultOutput
        check "the native build script cannot be used (see " & NativeBuildGuide & "):" in
          defaultOutput
        check "holds no finished build" notin defaultOutput
      finally:
        removeDir(tmp)

    # Seen to fail with the NIMPROJSTATIC_BUILD_ROOT refusal removed from
    # resolveNative: the relative roots ran the script, or used the finished build.
    # Seen to fail with `buildRoot.len > 0` removed: an empty root was refused.
    test "a relative NIMPROJSTATIC_BUILD_ROOT is refused in a compile":
      let tmp = createTempDir("nimProjStatic-", "-root")
      try:
        let
          b = tmp / "b"
          calls = tmp / "calls"
        createDir(b / "lib")
        createDir(b / "include")
        writeFile(b / "BUILD-INFO", run("--stamp " & target)[0])
        for f in [
          "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
          "include/proj.h",
        ]:
          writeFile(b / f, "")
        # A stand-in `sh`: it records that the script was run, and never builds.
        createDir(tmp / "bin")
        let sh = tmp / "bin" / "sh"
        writeFile(sh, "#!/bin/sh\necho \"$@\" >> \"$CALLS\"\nexit 2\n")
        setFilePermissions(sh, {fpUserRead, fpUserWrite, fpUserExec})
        writeFile(tmp / "p.nim", "import nimProjStatic\n")
        proc compile(n: int, root, flags, action: string): string =
          "cd " & quoteShell(tmp) & " && PATH=" & quoteShell(tmp / "bin") &
            ":\"$PATH\" CALLS=" & quoteShell(calls & $n) & " NIMPROJSTATIC_BUILD_ROOT=" &
            quoteShell(root) & " " & quoteShell(getCurrentCompilerExe()) & " " & action &
            " --skipParentCfg --hints:off --nimcache:" & quoteShell(
            tmp / ("cache" & $n)
          ) & " --path:" & quoteShell(testsDir.parentDir / "src") & flags & " p.nim"

        let
          given = " " & quoteShell("-d:nimProjStaticDir=" & b)
          noBuild = given & " -d:nimProjStaticNoAutoBuild"
          refused =
            [("", "c --compileOnly"), ("", "check"), (noBuild, "c --compileOnly")]
          # Empty (the same as unset to the script) and absolute are not refused.
          accepted = ["", tmp / "root"]
        var commands: seq[string]
        for (flags, action) in refused:
          commands.add compile(commands.len, "r", flags, action)
        for root in accepted:
          commands.add compile(commands.len, root, noBuild, "c --compileOnly")
        let results = sideBySide(commands, tmp)

        for i, (flags, action) in refused:
          let (output, code) = results[i]
          checkpoint flags & " " & action & ": " & output
          check code != 0
          check "nimProjStatic: NIMPROJSTATIC_BUILD_ROOT=r is a relative path, and " &
            "it must be absolute. In a shell write " &
            "NIMPROJSTATIC_BUILD_ROOT=\"$PWD/DIR\", in config.nims " &
            "putEnv(\"NIMPROJSTATIC_BUILD_ROOT\", thisDir() & \"/DIR\")" in output
          check not fileExists(calls & $i)

        for i, root in accepted:
          let (output, code) = results[refused.len + i]
          checkpoint root & ": " & output
          check code == 0

        # Run by hand, the script takes a relative root from the current folder.
        let (where, code) = run("--where " & target, "NIMPROJSTATIC_BUILD_ROOT=r", tmp)
        checkpoint where
        check code == 0
        check where.value("nimProjStatic-dir:") == expandFilename(tmp) / "r" / target
      finally:
        removeDir(tmp)

    # Seen to fail with the refusal removed from resolveNative: the finished
    # build stopped with "cannot open file: b/BUILD-INFO", the other cases ran
    # the script.
    # Seen to fail with isAbsoluteDir reduced to isAbsolute: C:\b was refused for
    # a Linux target.
    test "a relative -d:nimProjStaticDir is refused":
      let tmp = createTempDir("nimProjStatic-", "-relative")
      try:
        let
          app = tmp / "app"
          b = app / "b"
          calls = tmp / "calls"
        createDir(b / "lib")
        createDir(b / "include")
        writeFile(b / "BUILD-INFO", run("--stamp " & target)[0])
        for f in [
          "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
          "include/proj.h",
        ]:
          writeFile(b / f, "")
        # A stand-in `sh`: it records that the script was run, and never builds.
        createDir(tmp / "bin")
        let sh = tmp / "bin" / "sh"
        writeFile(sh, "#!/bin/sh\necho \"$@\" >> \"$CALLS\"\nexit 2\n")
        setFilePermissions(sh, {fpUserRead, fpUserWrite, fpUserExec})
        writeFile(app / "p.nim", "import nimProjStatic\n")
        proc compile(n: int, dir, flags, action: string): string =
          "cd " & quoteShell(app) & " && PATH=" & quoteShell(tmp / "bin") &
            ":\"$PATH\" CALLS=" & quoteShell(calls & $n) & " " &
            quoteShell(getCurrentCompilerExe()) & " " & action &
            " --skipParentCfg --hints:off --nimcache:" & quoteShell(
            tmp / ("cache" & $n)
          ) & " --path:" & quoteShell(testsDir.parentDir / "src") & " " &
            quoteShell("-d:nimProjStaticDir=" & dir) & flags & " p.nim"

        let
          refused = [
            ("b", "", "c --compileOnly"),
            ("b", "", "check"),
            ("b", " --os:windows --cpu:amd64 --cc:clang", "c --compileOnly"),
            ("missing", "", "c --compileOnly"),
            ("~/b", " -d:nimProjStaticNoAutoBuild", "c --compileOnly"),
          ]
          # A Windows host's path, compiling for Linux: not called relative.
          windowsPaths = ["C:\\b", "C:/b", "\\\\server\\b"]
        var commands: seq[string]
        for (dir, flags, action) in refused:
          commands.add compile(commands.len, dir, flags, action)
        for dir in windowsPaths:
          commands.add compile(
            commands.len, dir, " -d:nimProjStaticNoAutoBuild", "c --compileOnly"
          )
        let results = sideBySide(commands, tmp)

        for i, (dir, flags, action) in refused:
          let (output, code) = results[i]
          checkpoint dir & flags & " " & action & ": " & output
          check code != 0
          check "nimProjStatic: -d:nimProjStaticDir=" & dir &
            " is a relative path, and it must be absolute. On the command line " &
            "write \"-d:nimProjStaticDir=$PWD/DIR\", in config.nims " &
            "switch(\"define\", \"nimProjStaticDir=\" & thisDir() & \"/DIR\")" in output
          check not fileExists(calls & $i)

        for i, dir in windowsPaths:
          let (output, _) = results[refused.len + i]
          checkpoint dir & ": " & output
          check "is a relative path" notin output
      finally:
        removeDir(tmp)

    # Seen to fail with the root left out of the hint.
    # Seen to fail with `buildRoot.len > 0` removed from the hint: an empty root
    # was written into the command.
    # Seen to fail with `nimProjStaticDir.len == 0` removed: the command given
    # with a DIR named the root too.
    test "the hint of no native PROJ build names the build root":
      let tmp = createTempDir("nimProjStatic-", "-hint")
      try:
        # A copy of the package, which holds no build.
        let
          pkg = tmp / "package"
          copiedScript = pkg / "nimProjStatic" / "native" / "build.sh"
          program = tmp / "p.nim"
          root = tmp / "build root"
          dir = tmp / "out" / target
        createDir(copiedScript.parentDir)
        copyFile(script, copiedScript)
        writeFile(pkg / "nimProjStatic.nimble", "")
        writeFile(
          program,
          "import nimProjStatic/private/nativebuild\n" & "const native = resolveNative(" &
            copiedScript.escape & ", " & target.escape & ", \"9.9.0\")\n" &
            "{.error: native.error.}\n",
        )
        proc compile(cache, buildRoot, flags: string): string =
          "NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(buildRoot) & " " &
            quoteShell(getCurrentCompilerExe()) &
            " c --compileOnly --skipParentCfg --hints:off " &
            "-d:nimProjStaticNoAutoBuild --nimcache:" & quoteShell(tmp / cache) &
            " --path:" & quoteShell(testsDir.parentDir / "src") & flags & " " &
            quoteShell(program)

        let
          byHand = "sh " & quoteShell(copiedScript) & " " & target
          hints = [
            "run `NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(root) & " " & byHand & "` once",
            "run `" & byHand & "` once",
            "run `" & byHand & " " & quoteShell(dir) & "` once",
          ]
          results = sideBySide(
            [
              compile("set", root, ""),
              compile("empty", "", ""),
              compile("dir", root, " -d:nimProjStaticDir=" & quoteShell(dir)),
            ],
            tmp,
          )
        for i, (output, code) in results:
          checkpoint output
          check code != 0
          check "no native PROJ build" in output
          check hints[i] in output

        # Copied into a shell, the command looks where the compile looked (with
        # --where added, so that nothing is built).
        let command = results[0][0].split('`')[1]
        let (where, code) = execCmdEx(
          command.replace(
            quoteShell(copiedScript), quoteShell(copiedScript) & " --where"
          )
        )
        checkpoint where
        check code == 0
        check where.value("nimProjStatic-dir:") == root / target
      finally:
        removeDir(tmp)
