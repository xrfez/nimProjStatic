## A first compile on Windows itself: native/fetch.nims installs a small archive from a
## folder, and private/nativebuild.nim runs it, or says what to do. Paths include spaces,
## "ü" and cmd.exe metacharacters. A program named sh, first on PATH, must never be run.
## It uses Windows' own curl.exe, certutil.exe, tar.exe and fc.exe, and no network. Wine has
## none of the four that works: there, put stand-ins into the prefix's System32.
##
## Seen to fail with each of these changed alone. In fetch.nims: the SHA-256 not compared; the
## next address tried after wrong bytes; no address after the first; `://` not given to
## curl.exe; an error of tar.exe passed over; one `.partN` for two runs; any TARGET taken for
## the same, or none; a stale TARGET replaced; one try to rename; the staging name kept
## after a successful rename; a file that cannot be read taken for a different one, for the
## same, or read by readFile; one that is free by the second fc.exe taken for a different
## one; one try to read it; the message on the staging folder for it; a missing file left to
## fc.exe; one failed `md` taken for a folder that cannot be written, and that failure still
## counted for the next name; ROOT passed through cmd; a file in ROOT's path passed to mkDir;
## mkDir's error passed through with another exit code; a network folder
## accepted; the `.partN` folder kept. In nativebuild.nim: the script asked on Windows; each
## condition of fetchNative left out; the user's own folder not tried, or always; the user's
## or a project's configuration read by the script; the mirror's last separator kept, or
## the mirror asked last; the package's folder one level off. Also seen to fail with the
## missing stamp, mismatching stamp, or required files accepted before installation.
## Also seen to fail: the folder of the in-use download held with share mode 0, as a
## scanner holds it, on real Windows (CI 52760007744; Wine does not enforce a folder's
## share mode), and the linked file held with share mode 0 (under Wine too). In both cases
## the test "... also when it is in use" waits and gives code 1.

when defined(windows) and not defined(zigcc):
  import
    std/[os, osproc, sequtils, streams, strtabs, strutils, tempfiles, unittest, winlean]
  include ../src/nimProjStatic/private/nativebuild

  const
    version = "9.9.1"
    native =
      currentSourcePath().parentDir.parentDir / "src" / "nimProjStatic" / "native"
    target = "windows-x86_64"
    key = version & "-r99-" & target # a recipe that build.sh has no line for
    archive = "nimProjStatic-native-" & key & ".tar.gz"
    # What BUILD-INFO says of a finished build of recipe 99.
    stamp = stampText(native / "build.sh", target).splitLines
      .mapIt(if it.startsWith("recipe="): "recipe=99" else: it)
      .join("\n")

  let
    system32 = getEnv("SystemRoot") / "System32"
    tmp = createTempDir("nimProjStatic-", " ü")
    mirror = tmp / "mirror"
    shRan = tmp / "sh ran"

  proc finish(p: Process): (string, int) =
    ## The output and the exit code.
    ## By lines: on Windows readAll ends at a short read.
    var line = ""
    while p.outputStream.readLine(line):
      result[0].add line & "\n"
    result[1] = p.waitForExit
    p.close

  proc tool(folder, name: string, args: varargs[string]): string =
    ## What a tool of Windows prints, run in `folder`.
    let (output, code) = startProcess(
      system32 / name, workingDir = folder, args = args, options = {poStdErrToStdOut}
    ).finish
    doAssert code == 0, name & ": " & output
    result = output

  proc sha256(folder: string): string =
    ## Of the archive in `folder`.
    for line in tool(folder, "certutil.exe", "-hashfile", archive, "SHA256").splitLines:
      let word = line.replace(" ", "").toLowerAscii
      if word.len == 64 and word.allCharsInSet(HexDigits):
        result = word
    doAssert result.len == 64

  proc pack(folder: string, stamp = stamp, missing = ""): string =
    ## Writes a small archive into `folder`; the result is its SHA-256.
    for file in [
      "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
      "include/proj.h", "include/geodesic.h",
    ]:
      if file != missing:
        createDir((folder / target / file).parentDir)
        writeFile(folder / target / file, file)
    if missing != "BUILD-INFO":
      writeFile(folder / target / "BUILD-INFO", stamp)
    discard tool(folder, "tar.exe", "-czf", archive, target)
    removeDir(folder / target)
    result = sha256(folder)

  let sum = pack(mirror)

  proc startFetch(
      root, sum: string, urls: varargs[string], script = native / "fetch.nims"
  ): Process =
    startProcess(
      getCurrentCompilerExe(),
      args =
        @["e", "--hints:off", "--skipParentCfg", script, root, target] &
        @[archive, sum, stamp, RequiredFiles.join(" ")] & @urls,
      options = {poStdErrToStdOut},
    )

  proc fetch(root, sum: string, urls: varargs[string]): (string, int) =
    startFetch(root, sum, urls).finish

  proc fetchWithHook(root, command, hook: string): (string, int) =
    # Run a copy with a callback around `command` of cmd.exe to reproduce a specific
    # interleaving.
    let script = tmp / "hooked.nims"
    let source = readFile(native / "fetch.nims")
    const
      cmd = "proc cmd(command: string): bool ="
      receive = "proc receive("
    doAssert source.count(cmd) == 1 and source.count(receive) == 1
    writeFile(
      script,
      source.replace(cmd, "proc plainCmd(command: string): bool =").replace(
        receive,
        cmd & "\n" & "  if command.startsWith(" & escape(command & " ") & "):\n" & hook &
          "  else:\n    result = plainCmd(command)\n\n" & receive,
      ),
    )
    result = startFetch(root, sum, mirror / archive, script = script).finish

  proc hold(path: string, share: DWORD = 0): Handle =
    ## Opens a folder or a file for reading. With `share` 0 it is held for this program
    ## alone, as a scanner holds it; FILE_SHARE_READ or FILE_SHARE_WRITE leave it to others.
    result = createFileW(
      newWideCString(path),
      GENERIC_READ,
      share,
      nil,
      OPEN_EXISTING,
      FILE_FLAG_BACKUP_SEMANTICS,
      0,
    )
    doAssert result != INVALID_HANDLE_VALUE

  proc names(dir: string): seq[string] =
    for _, path in walkDir(dir, relative = true):
      result.add path

  proc installed(root: string): bool =
    ## Whether `root` holds the small archive and nothing beside it.
    let dir = root / target
    result =
      root.names == @[target] and fileExists(dir / "PREBUILT") and
      readFile(dir / "PREBUILT") == archive & " " & sum & "\n" and
      readFile(dir / "BUILD-INFO") == stamp and
      readFile(dir / "lib" / "libproj.a") == "lib/libproj.a" and
      sequtils.toSeq(walkDirRec(dir)).len == 8

  suite "fetch.nims":
    test "a good archive is installed, from a path or an address":
      for i, url in [
        mirror / archive,
        "file:///" &
          (mirror / archive).replace('\\', '/').multiReplace(
            (" ", "%20"), ("ü", "%C3%BC")
          ),
      ]:
        let (output, code) = fetch(tmp / "good" & $i, sum, url)
        checkpoint output
        check code == 0
        check installed(tmp / "good" & $i)

    test "a missing root with cmd metacharacters is created literally":
      let parent = createTempDir("nimProjStatic-", "")
      putEnv("NPS_TEST_NAME", "expanded")
      let root = parent / "R&D%NPS_TEST_NAME%^!NPS_TEST_NAME!'"
      let (output, code) = fetch(root, sum, mirror / archive)
      checkpoint output
      check code == 0
      check dirExists(root)
      if dirExists(root):
        check installed(root)
      check names(parent) == @[root.extractFilename]
      removeDir(parent)
      delEnv("NPS_TEST_NAME")

    test "one wrong byte stops it, though the next address has the right file":
      let bad = tmp / "bad" / archive
      createDir(bad.parentDir)
      var bytes = readFile(mirror / archive)
      bytes[^1] = chr(bytes[^1].ord xor 1)
      writeFile(bad, bytes)
      let (output, code) = fetch(tmp / "wrong", sum, bad, mirror / archive)
      checkpoint output
      check code == 1
      check bad & ": certutil.exe does not confirm SHA-256 " & sum in output
      check output.count("== download") == 1
      check names(tmp / "wrong").len == 0

    test "nothing received: the next address, and after the last what to do":
      let none = tmp / "none" / archive
      var (output, code) = fetch(tmp / "nothing", sum, none, none)
      checkpoint output
      check code == 1
      check "could not download " & archive & ". Check the network" in output
      check "NIMPROJSTATIC_MIRROR" in output
      check output.count("== download " & none) == 2
      check names(tmp / "nothing").len == 0
      (output, code) = fetch(tmp / "next", sum, none, mirror / archive)
      checkpoint output
      check code == 0
      check installed(tmp / "next")

    test "four at once: each has a folder of its own, and one result is left":
      let running = newSeqWith(4, startFetch(tmp / "at once", sum, mirror / archive))
      for p in running:
        let (output, code) = p.finish
        checkpoint output
        check code == 0
      check installed(tmp / "at once")

    test "a staging folder that another run takes after rename stays":
      let root = tmp / "handoff"
      let (output, code) = fetchWithHook(
        root, "ren",
        """
    result = plainCmd(command)
    if result:
      mkDir(target & ".part1")
      writeFile(target & ".part1/second", "the second run")
""",
      )
      checkpoint output
      check code == 0
      let second = (root / (target & ".part1")) / "second"
      check fileExists(second)
      if fileExists(second):
        check readFile(second) == "the second run"
        removeDir(second.parentDir)
      check installed(root)

    test "a rename that keeps failing stops after ten tries":
      let root = tmp / "held"
      let (output, code) = fetchWithHook(root, "ren", "    result = false\n")
      checkpoint output
      check code == 1
      check output.count("== waiting: " & (root / target)) == 9
      check "cannot rename " & (root / target) & ".part1 to " & target in output
      check names(root).len == 0

    test "the same download is left alone, also when it is in use":
      check fetch(tmp / "same", sum, mirror / archive)[1] == 0
      # The folder as a process holds it whose current folder it is, and lib/libproj.a
      # as a linker does: both at once.
      let
        folder = hold(tmp / "same" / target, FILE_SHARE_READ or FILE_SHARE_WRITE)
        lib = hold(tmp / "same" / target / "lib" / "libproj.a", FILE_SHARE_READ)
        (output, code) = fetch(tmp / "same", sum, mirror / archive)
      discard closeHandle(lib)
      discard closeHandle(folder)
      checkpoint output
      check code == 0
      check "waiting" notin output
      check installed(tmp / "same")

    test "a file of the same download that another program holds: read when it is free":
      let
        root = tmp / "busy"
        file = root / target / "lib" / "libz.a"
      check fetch(root, sum, mirror / archive)[1] == 0
      var held = hold(file)
      let (output, code) = fetch(root, sum, mirror / archive)
      discard closeHandle(held)
      checkpoint output
      check code == 1
      check "cannot read every file in " & (root / target) & ". Another" in output
      check output.count("== waiting: " & (root / target) & " cannot be read yet") == 9
      check "holds no finished build" notin output
      check installed(root)

      held = hold(file)
      let second = startFetch(root, sum, mirror / archive)
      var line = ""
      while "== waiting" notin line and second.outputStream.readLine(line):
        checkpoint line
      discard closeHandle(held)
      check "cannot be read yet" in line
      let (rest, secondCode) = second.finish
      checkpoint rest
      check secondCode == 0
      check installed(root)

    test "a file that is free again right after the comparison is not a different one":
      let root = tmp / "free again"
      check fetch(root, sum, mirror / archive)[1] == 0
      let (output, code) = fetchWithHook(
        root, "\"!SystemRoot!\\System32\\fc.exe\"",
        """
    result = getEnv("NPS_TEST_FC") == "held" and plainCmd(command)
    putEnv("NPS_TEST_FC", "held")
""",
      )
      checkpoint output
      check code == 0
      check output.count("cannot be read yet") == 1
      check installed(root)

    test "a staging name that another run gives up at once is tried again":
      # The first and the third `md` fail with nothing there; at the second, .part1 is.
      let root = tmp / "given up"
      let (output, code) = fetchWithHook(
        root, "md",
        """
    let tries = getEnv("NPS_TEST_MD") & "."
    putEnv("NPS_TEST_MD", tries)
    if tries.len == 2:
      mkDir(target & ".part1")
    result = tries.len > 3 and plainCmd(command)
""",
      )
      checkpoint output
      check code == 0
      check names(root / (target & ".part1")).len == 0
      removeDir(root / (target & ".part1"))
      check installed(root)

    test "a file that is no archive installs nothing":
      let odd = tmp / "odd"
      createDir(odd)
      writeFile(odd / archive, "no archive")
      let (output, code) = fetch(tmp / "unpacked", sha256(odd), odd / archive)
      checkpoint output
      check code == 1
      check "tar.exe could not unpack " & archive in output
      check names(tmp / "unpacked").len == 0

    test "a stale target stays with or without PREBUILT":
      for downloaded in [false, true]:
        let root = tmp / ("stale-" & $downloaded)
        let old = root / target
        createDir(old)
        writeFile(old / "BUILD-INFO", "an older recipe")
        if downloaded:
          writeFile(old / "PREBUILT", "an older archive")
        let (output, code) = fetch(root, sum, mirror / archive)
        checkpoint output
        check code == 1
        check old & " holds no finished build of this recipe" in output
        check "Move it away or delete it" in output
        check names(root) == @[target]
        check readFile(old / "BUILD-INFO") == "an older recipe"
        if downloaded:
          check readFile(old / "PREBUILT") == "an older archive"

    test "a file at the target path stays":
      let root = tmp / "occupied"
      let file = root / target
      createDir(root)
      writeFile(file, "the user's")
      let (output, code) = fetch(root, sum, mirror / archive)
      checkpoint output
      check code == 1
      check file & " holds no finished build of this recipe" in output
      check "Move it away or delete it" in output
      check names(root) == @[target]
      check readFile(file) == "the user's"

    test "a folder that cannot be written has an exit code of its own":
      writeFile(tmp / "file", "")
      for root in [
        tmp / "file" / "build",
        tmp / "invalid<root>",
        r"\\server\share\build",
        "//server/share",
      ]:
        let (output, code) = fetch(root, sum, mirror / archive)
        checkpoint output
        check code == 3
        check "cannot write in the folder " & root in output
        check ("in a network folder" in output) == (root[0] in {'\\', '/'})
      # The folder is there, and none can be made in it.
      createDir(tmp / "full")
      writeFile(tmp / "full" / target & ".part1", "")
      let (output, code) = fetch(tmp / "full", sum, mirror / archive)
      checkpoint output
      check code == 3
      check "cannot write in the folder " & tmp / "full" in output

  suite "the compile on Windows":
    # A sh that says it ran, for the PATH of each compile.
    let tools = tmp / "tools"
    createDir(tools)
    writeFile(tmp / "sh.nim", "writeFile(" & shRan.escape & ", \"\")\nquit 1\n")
    let (built, builtCode) = execCmdEx(
      quoteShellCommand(
        [
          getCurrentCompilerExe(),
          "c",
          "--hints:off",
          "--skipParentCfg",
          "--nimcache:" & tmp / "cache-sh",
          "-o:" & tools / "sh.exe",
          tmp / "sh.nim",
        ]
      )
    )
    doAssert builtCode == 0, built

    proc package(name: string, sum = sum): string =
      ## A copy of what a compile needs of the package, with `sum` in the table.
      result = tmp / name
      let copy = result / "src" / "nimProjStatic"
      createDir(copy / "native")
      createDir(copy / "private")
      writeFile(result / "nimProjStatic.nimble", "")
      copyFile(native / "fetch.nims", copy / "native" / "fetch.nims")
      copyFile(
        native.parentDir / "private" / "nativebuild.nim",
        copy / "private" / "nativebuild.nim",
      )
      const table = "case $PROJ_VERSION-r$RECIPE-$target in"
      let script = readFile(native / "build.sh")
      doAssert script.count(table) == 1 and script.count("\nRECIPE=") == 1
      var lines = script.splitLines
      for line in lines.mitems:
        if line.startsWith("RECIPE="):
          line = "RECIPE=99"
        elif table in line and sum.len > 0:
          line.add "\n    " & key & ") echo " & sum & " ;;"
      writeFile(copy / "native" / "build.sh", lines.join("\n"))
      writeFile(
        result / "p.nim",
        "import nimProjStatic/private/nativebuild\n" &
          "const found = resolveNative(currentSourcePath()[0 .. ^\"/p.nim\".len] & " &
          "\"src/nimProjStatic/native/build.sh\", " &
          "(when defined(windows): \"windows-x86_64\" else: \"linux-x86_64\"), " &
          version.escape & ")\n" &
          "static: echo \"dir=\", found.dir, \"\\nerror=\", found.error\n",
      )

    proc compile(
        package: string,
        flags: openArray[string] = [],
        command = "c",
        mirror = mirror,
        root = "",
    ): string =
      ## What the compiler says. No address but a folder's is ever given to curl.exe,
      ## unless a case lacks its file there.
      let env = newStringTable(modeCaseInsensitive)
      for name, value in envPairs():
        env[name] = value
      env["PATH"] = tools & ";" & getEnv("PATH")
      env["APPDATA"] = package / "appdata"
      env["LOCALAPPDATA"] = package / "local"
      env["NIMPROJSTATIC_MIRROR"] = mirror
      env["NIMPROJSTATIC_BUILD_ROOT"] = root
      let (output, code) = startProcess(
        getCurrentCompilerExe(),
        args =
          @[command, "--compileOnly", "--skipUserCfg", "--skipParentCfg"] &
          @[
            "--hints:off",
            "--nimcache:" & package / "cache",
            "--path:" & package / "src",
          ] & @flags & @[package / "p.nim"],
        env = env,
        options = {poStdErrToStdOut},
      ).finish
      checkpoint output
      check code == 0
      result = output.replace('\\', '/')

    proc slashes(path: string): string =
      path.replace('\\', '/')

    test "a first compile downloads the library, and the next one finds it":
      let p = package("first")
      # A project around the package, and the user, have settings of their own.
      createDir(p / "appdata" / "nim")
      writeFile(p / "appdata" / "nim" / "config.nims", "quit 7")
      writeFile(p / "src" / "config.nims", "quit 7")
      let first = compile(p)
      check "nimProjStatic: getting PROJ " & version in first
      check "dir=" & slashes(p / "build" / target) & "\nerror=\n" in first
      check installed(p / "build")
      let second = compile(p, mirror = "")
      check "getting PROJ" notin second
      check "dir=" & slashes(p / "build" / target) & "\nerror=\n" in second
      # A file that has gone since, as when a virus scanner takes it away.
      removeFile(p / "build" / target / "lib" / "libz.a")
      let stale = compile(p)
      check slashes(p / "build" / target) & " holds no finished build" in stale
      check "Move it away or delete it" in stale
      check names(p / "build") == @[target]
      check not fileExists(p / "build" / target / "lib" / "libz.a")

    test "a package folder that cannot be written: the user's own folder":
      let p = package("read-only")
      writeFile(p / "build", "") # no folder can be made there
      let own = p / "local" / "nimProjStatic" / version
      check "dir=" & slashes(own / target) & "\nerror=\n" in compile(p)
      check installed(own)
      check "getting PROJ" notin compile(p, mirror = "")

    test "NIMPROJSTATIC_BUILD_ROOT chooses the folder":
      let p = package("root")
      check "dir=" & slashes(p / "my root" / target) & "\nerror=\n" in
        compile(p, root = p / "my root")
      check installed(p / "my root")
      check not dirExists(p / "build")
      writeFile(p / "file", "")
      let refused = compile(p, root = p / "file" / "root")
      check "cannot write in the folder " & slashes(p / "file" / "root") in refused
      check not dirExists(p / "local")

    test "wrong bytes stop the compile":
      let p = package("wrong sum", "0".repeat(64))
      let output = compile(p, mirror = mirror & "\\")
      check slashes(mirror) & "/" & archive & ": certutil.exe" in output
      check output.count("== download") == 1 # the mirror is asked first
      check "error=nimProjStatic: getting the native PROJ failed:\n" in output
      check "certutil.exe does not confirm SHA-256 " & "0".repeat(64) in output
      check "`sh build.sh windows-x86_64`" in output
      check names(p / "build").len == 0

    test "an archive of another recipe is refused":
      let
        other = tmp / "other"
        p = package("other recipe", pack(other, stamp.replace("=99", "=98")))
      check archive & " holds no finished build of this recipe" in
        compile(p, mirror = other)
      check names(p / "build").len == 0

    test "a matching checksum cannot install an archive with missing files":
      for i, missing in ["BUILD-INFO", "lib/libz.a"]:
        let mirrorWithMissing = tmp / ("missing-" & $i)
        let p = package("incomplete-" & $i, pack(mirrorWithMissing, missing = missing))
        check archive & " holds no finished build of this recipe" in
          compile(p, mirror = mirrorWithMissing)
        check names(p / "build").len == 0

    test "a compile that may not download, or has nothing to, says what to do":
      let p = package("not now")
      let missing =
        "error=nimProjStatic: no finished build of this recipe for windows-x86_64 in "
      var output = compile(p, ["-d:nimProjStaticNoAutoBuild"])
      check missing & slashes(p / "build") & " (-d:nimProjStaticNoAutoBuild is set)" in
        output
      check "compile once without it to download " & archive in output

      output = compile(p, ["-d:nimProjStaticFromSource"])
      check missing & slashes(p / "build") & " that was made from source" in output
      check "`sh build.sh --from-source windows-x86_64`" in output

      let dir = p / "named"
      createDir(dir)
      output = compile(p, ["-d:nimProjStaticDir=" & dir])
      check missing & slashes(dir) & ". Build it on Linux or WSL" in output
      check names(dir).len == 0

      output = compile(p, ["--os:linux"])
      check "on Windows there is no way to get the libraries for linux-x86_64" in output

      let empty = package("empty table", "")
      output = compile(empty)
      check "there is no archive of recipe 99 to download. Build it on Linux or WSL" in
        output
      check not dirExists(p / "build") and not dirExists(empty / "build")

    test "an editor's check downloads nothing":
      let p = package("check")
      let output = compile(p, command = "check")
      check "dir=" & slashes(p / "build" / target) & "\nerror=\n" in output
      check "getting PROJ" notin output
      check not dirExists(p / "build")

    test "a finished folder that the user names is used":
      let p = package("named folder")
      check fetch(p / "mine", sum, mirror / archive)[1] == 0
      let dir = p / "mine" / target
      check "dir=" & slashes(dir) & "\nerror=\n" in
        compile(p, ["-d:nimProjStaticDir=" & dir, "-d:nimProjStaticNoAutoBuild"])
      removeFile(dir / "PREBUILT")
      check "dir=" & slashes(dir) & "\nerror=\n" in
        compile(p, ["-d:nimProjStaticFromSource"], root = dir.parentDir)

    test "no compile ran sh":
      check not fileExists(shRan)

  removeDir(tmp)
