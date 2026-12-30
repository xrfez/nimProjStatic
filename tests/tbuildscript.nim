# native/build.sh, without building: where it looks, its lock, and its
# downloads (from a local copy of the sources, never the network).
# macOS builds use a faked uname. Seen to fail with the Darwin default, host
# check or stamp exemption removed, and with either -arch setting, either
# export, SQLite's locking flag, or the Apple archive rules reverted.
# The CMake hint fails without its brew command. The ps lock test fails
# with LC_ALL=C removed: a live lock looks stale in another locale.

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

  # A build with stand-ins for the tools: the script runs from its first line to
  # its last on a copy of the sources, and nothing is downloaded or compiled.
  # The stand-in for cmake notes each build of PROJ in the file builds, and ends
  # it when the file go is there. `sleep` is short, and notes in NAME.polls that
  # the script waited once more.
  proc standIns(dir: string) =
    createDir(dir / "bin")
    for (name, body) in {
      "cmake": """
case $1 in
  -E)
    name=$(basename "$4" .zip)
    mkdir "${name%.tar.gz}"
    cd "${name%.tar.gz}"
    touch sqlite3.h sqlite3ext.h zlib.h zconf.h ;;
  -S)
    printf '%s\n' "${MACOSX_DEPLOYMENT_TARGET:-}" > "$STANDINS/${4##*/}.deployment"
    printf '%s\n' "$@" > "$STANDINS/${4##*/}.configure" ;;
  --build)
    case $2 in
      */proj)
        echo build >> "$STANDINS/builds"
        while [ -d "$STANDINS" ] && [ ! -e "$STANDINS/go" ]; do /bin/sleep 0.05; done ;;
    esac ;;
  --install)
    mkdir -p "$2inst/lib" "$2inst/include"
    touch "$2inst/lib/libtiff.a" "$2inst/lib/libproj.a" "$2inst/include/proj.h" \
      "$2inst/include/proj_experimental.h" "$2inst/include/proj_constants.h" \
      "$2inst/include/geodesic.h" ;;
esac
""",
      "cc": """
printf '%s\n' "$*" >> "$STANDINS/cc-calls"
while [ $# -gt 1 ]; do [ "$1" = -o ] && : > "$2"; shift; done
exit 0
""",
      "c++": "exit 1\n",
      "ar": """
printf '%s %s\n' "$1" "${2##*/}" >> "$STANDINS/ar-calls"
printf '%s\n' "${ZERO_AR_DATE:-}" >> "$STANDINS/ar-dates"
: > "$2"
""",
      "curl": "exit 1\n",
      "wget": "exit 1\n",
      "sleep": "echo poll >> \"$POLLS\"\nexec /bin/sleep 0.1\n",
    }:
      writeFile(dir / "bin" / name, "#!/bin/sh\n" & body)
      setFilePermissions(dir / "bin" / name, {fpUserRead, fpUserWrite, fpUserExec})

  proc fakeUname(dir, system, machine: string) =
    let uname = dir / "bin" / "uname"
    writeFile(
      uname,
      "#!/bin/sh\ncase $1 in\n  -s) echo " & system & " ;;\n  -m) echo " & machine &
        " ;;\n  *) exit 1 ;;\nesac\n",
    )
    setFilePermissions(uname, {fpUserRead, fpUserWrite, fpUserExec})

  proc package(dir: string): string =
    # A copy of the package in dir, with a build folder of its own: its script.
    result = dir / "nimProjStatic" / "native" / "build.sh"
    createDir(result.parentDir)
    copyFile(script, result)
    writeFile(dir / "nimProjStatic.nimble", "")

  proc withStandIns(dir, name, command: string, root = ""): string =
    "env PATH=" & quoteShell(dir / "bin") & ":\"$PATH\" CC=cc CXX=c++ STANDINS=" &
      quoteShell(dir) & " POLLS=" & quoteShell(dir / name & ".polls") &
      " NIMPROJSTATIC_MIRROR=" & quoteShell(sources) & " NIMPROJSTATIC_BUILD_ROOT=" &
      quoteShell(root) & " XDG_CACHE_HOME=" & quoteShell(dir / "cache") & " " & command

  proc compileCommand(dir, name, script, flags: string): string =
    # A compile that prints what resolveNative answers with that script.
    let program = dir / name & ".nim"
    writeFile(
      program,
      "import nimProjStatic/private/nativebuild\n" & "const native = resolveNative(" &
        script.escape & ", " & target.escape & ", \"9.9.1\")\n" &
        "static: echo \"dir=\", native.dir, \"\\nerror=\", native.error\n",
    )
    quoteShell(getCurrentCompilerExe()) &
      " c --compileOnly --skipParentCfg --hints:off --nimcache:" &
      quoteShell(dir / name & "-nimcache") & " --path:" &
      quoteShell(testsDir.parentDir / "src") & " " & flags & " " & quoteShell(program)

  type PrebuiltFixture = object
    dir, script, root, outDir, tools, mirror, archive, sum: string

  proc sha256(path: string): string =
    let (output, code) = execCmdEx(quoteShellCommand(["sha256sum", path]))
    doAssert code == 0, output
    result = output.splitWhitespace[0]

  proc prebuiltFixture(dir: string): PrebuiltFixture =
    let
      seed = dir / "seed"
      mirror = dir / "mirror"
      tools = dir / "tools"
      copy = package(dir / "pkg")
      (stamp, stampCode) = run("--stamp " & target)
    doAssert stampCode == 0, stamp
    let
      recipe = stamp.value("recipe=")
      version = stamp.value("proj=")
      key = version & "-r" & recipe & "-" & target
      archive = "nimProjStatic-native-" & key & ".tar.gz"
    standIns(dir)
    writeFile(dir / "go", "")
    let (build, buildCode) = execCmdEx(
      withStandIns(
        dir,
        "seed",
        "timeout 60 sh " & quoteShell(script) & " --from-source " & target,
        seed,
      )
    )
    doAssert buildCode == 0, build
    createDir(mirror)
    let (packed, packCode) = execCmdEx(
      quoteShellCommand(
        [
          "env",
          "NIMPROJSTATIC_BUILD_ROOT=" & seed,
          "sh",
          script.parentDir / "pack.sh",
          target,
        ]
      ),
      workingDir = mirror,
    )
    doAssert packCode == 0, packed
    for file in walkFiles(seed / "downloads" / "*"):
      createSymlink(file, mirror / file.extractFilename)
    removeFile(dir / "builds")
    let sum = sha256(mirror / archive)
    let
      table = "case $PROJ_VERSION-r$RECIPE-$target in\n"
      contents = readFile(copy)
    writeFile(
      copy, contents.replace(table, table & "    " & key & ") echo " & sum & " ;;\n")
    )

    # A PATH that can install an archive but cannot build from source.
    createDir(tools)
    for name in [
      "sh", "bash", "dirname", "uname", "mkdir", "tar", "gzip", "cat", "rm", "mv", "cp",
      "sed", "cut", "sha256sum", "tail", "timeout",
    ]:
      createSymlink(findExe(name), tools / name)
    for name in ["curl", "wget"]:
      createSymlink(dir / "bin" / name, tools / name)
    writeFile(tools / "cmake", "#!/bin/sh\nexit 1\n")
    setFilePermissions(tools / "cmake", {fpUserRead, fpUserExec})
    let getconf = tools / "getconf"
    writeFile(
      getconf,
      """
#!/bin/sh
if [ "$FIXTURE_GLIBC" = fail ]; then echo "glibc 2.28"; exit 1; fi
echo "$FIXTURE_GLIBC"
""",
    )
    setFilePermissions(getconf, {fpUserRead, fpUserExec})
    createSymlink(getconf, dir / "bin" / "getconf")
    result = PrebuiltFixture(
      dir: dir,
      script: copy,
      root: dir / "root",
      outDir: dir / "named output",
      tools: tools,
      mirror: mirror,
      archive: archive,
      sum: sum,
    )

  proc environment(
      f: PrebuiltFixture, withBuildTools = false, glibc = "glibc 2.28"
  ): string =
    let path =
      if withBuildTools:
        quoteShell(f.dir / "bin") & ":\"$PATH\""
      else:
        quoteShell(f.tools)
    "env PATH=" & path & " FIXTURE_GLIBC=" & quoteShell(glibc) &
      " JOBS=1 CC=cc CXX=c++ STANDINS=" & quoteShell(f.dir) & " NIMPROJSTATIC_MIRROR=" &
      quoteShell(f.mirror) & " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(f.root) & " "

  proc call(
      f: PrebuiltFixture,
      args = "",
      withBuildTools = false,
      glibc = "glibc 2.28",
      shell = "sh",
  ): (string, int) =
    execCmdEx(
      f.environment(withBuildTools, glibc) & "timeout 60 " & shell & " " &
        quoteShell(f.script) & " " & args & " " & target & " " & quoteShell(f.outDir)
    )

  proc start(dir, name, command: string): Process =
    # The command in the background, its output in NAME.out. The process is the
    # command itself, not a shell around it.
    startProcess(
      "/bin/sh",
      args =
        ["-c", "exec " & command & " > " & quoteShell(dir / name & ".out") & " 2>&1"],
    )

  proc lineCount(path: string): int =
    if fileExists(path):
      result = readFile(path).countLines - 1

  proc locksIn(dir: string): seq[string] =
    for path in walkDirRec(dir, yieldFilter = {pcFile, pcDir}):
      if ".lock" in path.extractFilename:
        result.add path

  template waitUntil(cond: untyped) =
    # A minute at most: other tests may load the machine.
    var tries = 0
    while not cond and tries < 1200:
      sleep(50)
      inc tries
    check cond

  proc stop(processes: openArray[Process]) =
    for p in processes:
      if p.running:
        p.kill
      discard p.waitForExit
      p.close

suite "the native build script":
  when defined(nimProjStaticRunner):
    # Seen to fail without the define in the runner's compiler arguments.
    test "the runner requests source builds":
      check defined(nimProjStaticFromSource)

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
          "include/proj.h", "include/geodesic.h",
        ]:
          writeFile(b / f, "")
        discard execCmdEx("chmod -R a-w " & quoteShell(pkg / "build"))
        let (o, code) = execCmdEx(
          "NIMPROJSTATIC_BUILD_ROOT= XDG_CACHE_HOME=" & quoteShell(pkg / "cache") &
            " sh " & quoteShell(pkg / "src" / "nimProjStatic" / "native" / "build.sh") &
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
          check fileExists(root / "downloads" / "proj-9.9.1.tar.gz")
        finally:
          removeDir(root)

    # Seen to fail, one at a time, with the removal of LOCK.reap left out of
    # `finish` (the first case leaves it), and with `reaping` emptied after the rm
    # of LOCK.reap instead of before (the second removes another waiter's).
    test "a waiter stopped while it removes a dead build's lock":
      let tmp = createTempDir("nimProjStatic-", "-reap")
      try:
        # An rm that stops the script the first time it has removed a folder named
        # $STOP; after LOCK.reap, another waiter has made its own by then.
        createDir(tmp / "bin")
        writeFile(
          tmp / "bin" / "rm",
          """
#!/bin/sh
/bin/rm "$@" || exit
for a; do last=$a; done
if [ "${last##*/}" = "$STOP" ] && mkdir "$NIMPROJSTATIC_BUILD_ROOT/stopped" 2>/dev/null; then
  case $STOP in *.reap) mkdir "$last" ;; esac
  kill -TERM $PPID
fi
""",
        )
        setFilePermissions(tmp / "bin" / "rm", {fpUserRead, fpUserExec})
        for (stopAt, left) in {
          "build.lock": newSeq[string](), "build.lock.reap": @["build.lock.reap"]
        }:
          let root = tmp / ("root of " & stopAt)
          createDir(root / "build.lock")
          writeFile(root / "build.lock" / "owner", "999999 1")
          let (o, code) = run(
            "--download " & target,
            "PATH=" & quoteShell(tmp / "bin") & ":\"$PATH\" STOP=" & stopAt &
              " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(root) & " NIMPROJSTATIC_MIRROR=" &
              quoteShell(sources),
          )
          checkpoint stopAt & ": " & o
          check code == 130
          check "removing the lock" in o
          var locks: seq[string]
          for path in locksIn(root):
            locks.add path.relativePath(root)
          check locks == left
      finally:
        removeDir(tmp)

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
        check fileExists(root / "downloads" / "tiff-4.7.2.tar.gz")
        p.close()
      finally:
        removeDir(root)

    # Seen to fail with the Windows Zig compiler wrappers' -s flag removed.
    # Seen to fail when the Windows archiver is given Linux's D modifier.
    # The archive checks fail without either weak-member exclusion, occurrence
    # extraction, any replacement compile, stripping, or the symbol map, and with
    # libc++abi's cxa_exception_storage.obj (native thread-local storage) or one of
    # libc++'s memory_resource.obj and barrier.obj left in. Also with one of the four
    # names of windows-ucrt.cpp left out of the symbol map, or without the `$` after them.
    test "Windows wrappers and archive prepare COFF for MinGW GCC":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-windows-paths"))
      try:
        standIns(tmp)
        writeFile(tmp / "go", "")
        for (tool, body) in {
          "zig": """
#!/bin/sh
set -eu
case $1 in
  cc|c++)
    printf '%s\n' "$*" >> "$STANDINS/zig-calls"
    case " $* " in
      *" -v probe.cpp "*)
        mkdir -p cache/runtime
        touch cache/runtime/c++.lib cache/runtime/c++abi.lib cache/runtime/unwind.lib
        echo 'lld-link cache/runtime/c++abi.lib cache/runtime/c++.lib cache/runtime/unwind.lib'
        if [ "${BROKEN_PROBE:-}" = link ]; then echo "probe link failed"; exit 1; fi
        if [ "${BROKEN_PROBE:-}" = runtime ]; then rm cache/runtime/unwind.lib; fi ;;
    esac
    shift; exec cc "$@" ;;
  ar) case $2 in
    t) case ${3##*/} in
      libproj.a) printf '%s\n' proj.obj proj.obj ;;
      c++.lib) printf 'cache/runtime/%s\n' libcxx.obj new.obj memory_resource.obj barrier.obj ;;
      c++abi.lib) printf '%s\n' cxa.obj cxa_exception_storage.obj stdlib_new_delete.obj ;;
      unwind.lib) echo unwind.obj ;;
    esac ;;
    x) case ${3##*/} in
      libproj.a) touch proj.obj ;;
      c++.lib) touch libcxx.obj new.obj memory_resource.obj barrier.obj ;;
      c++abi.lib) touch cxa.obj cxa_exception_storage.obj stdlib_new_delete.obj ;;
      unwind.lib) touch unwind.obj ;;
    esac ;;
    xN) printf '%s\n' "$3 $5" >> "$STANDINS/occurrences" ;;
    rcs) case ${3##*/} in
      libproj.a) dest=$3; shift 3; printf '%s\n' "$@" > "$dest" ;;
      *) shift; exec ar "$@" ;;
    esac ;;
    *) exit 2 ;;
  esac ;;
esac
""",
          "llvm-nm": """
#!/bin/sh
printf '%s\n' '_Znwy T 0 0' '__cxa_throw T 0 0' '_Unwind_Resume T 0 0' \
  '__dynamic_cast T 0 0' '__gxx_personality_seh0 T 0 0' '__unw_step T 0 0' \
  'unw_step T 0 0' '.refptr._ZTIi R 0 0' 'proj_info T 0 0' 'sscanf T 0 0' \
  'swprintf T 0 0' 'strtold T 0 0' 'wcstold T 0 0' 'sscanf_s T 0 0'
""",
          "llvm-objcopy": """
#!/bin/sh
printf '%s\n' "$*" >> "$STANDINS/objcopy-calls"
""",
        }:
          let file = tmp / "bin" / tool
          writeFile(file, body)
          setFilePermissions(file, {fpUserRead, fpUserWrite, fpUserExec})
        let
          root = tmp / "build"
          windows = "windows-x86_64"
          build =
            "env KEEP_WORK=1 timeout 60 sh " & quoteShell(script) & " --from-source " &
            windows
          cpp = root / windows / "work" / "bin" / "zig-c++"
        let (output, code) = execCmdEx(withStandIns(tmp, "windows", build, root))
        checkpoint output
        require code == 0
        let (cppOutput, cppCode) =
          execCmdEx(withStandIns(tmp, "cpp", quoteShell(cpp) & " -c probe.cpp", root))
        checkpoint cppOutput
        require cppCode == 0
        let calls = readFile(tmp / "zig-calls")
        check "cc -target x86_64-windows-gnu -s " in calls
        check "c++ -target x86_64-windows-gnu -s " in calls
        let archiveCalls = readFile(tmp / "ar-calls").splitLines
        check "rcs libsqlite3.a" in archiveCalls
        check "rcs libz.a" in archiveCalls
        check readFile(tmp / "occurrences") == "1 proj.obj\n2 proj.obj\n"
        check "windows-new-delete.cpp -o objects/00006.obj" in calls
        check "windows-exception-globals.cpp -o objects/00007.obj" in calls
        check "windows-ucrt.cpp -o objects/00008.obj" in calls
        let
          members = readFile(root / windows / "lib" / "libproj.a").splitWhitespace
          objcopyCalls = readFile(tmp / "objcopy-calls").strip.splitLines
        check members ==
          @[
            "objects/00001.obj", "objects/00002.obj", "objects/00003.obj",
            "objects/00004.obj", "objects/00005.obj", "objects/00006.obj",
            "objects/00007.obj", "objects/00008.obj",
          ]
        require objcopyCalls.len == members.len
        for i, member in members:
          check objcopyCalls[i] ==
            "--strip-debug --remove-section=.drectve --redefine-syms=symbol-map " &
            member
        for folder in walkDirs(root / windows / "work" / "coff.*"):
          check readFile(folder / "symbol-map") == """
.refptr._ZTIi nps_.refptr._ZTIi
_Unwind_Resume nps__Unwind_Resume
_Znwy nps__Znwy
__cxa_throw nps___cxa_throw
__dynamic_cast nps___dynamic_cast
__gxx_personality_seh0 nps___gxx_personality_seh0
__unw_step nps___unw_step
sscanf nps_sscanf
strtold nps_strtold
swprintf nps_swprintf
unw_step nps_unw_step
wcstold nps_wcstold
"""
        for (failure, message) in [
          ("link", "probe link failed"),
          ("runtime", "could not find Zig's unwind.lib on its Windows C++ link line"),
        ]:
          let (failedOutput, failedCode) = execCmdEx(
            withStandIns(
              tmp, failure, "env BROKEN_PROBE=" & failure & " " & build, tmp / failure
            )
          )
          checkpoint failedOutput
          check failedCode == 1
          check message in failedOutput
      finally:
        removeDir(tmp)

    # Seen to fail with each LLVM tool's requirement removed in turn.
    test "Windows source builds name the missing LLVM tool":
      let tmp = createTempDir("nimProjStatic-", "-llvm")
      defer:
        removeDir(tmp)
      for tool in ["sh", "dirname", "uname", "mkdir", "cmake"]:
        createSymlink(findExe(tool), tmp / tool)
      for tool in ["curl", "zig"]:
        createSymlink(findExe("sh"), tmp / tool)
      let env =
        "PATH=" & quoteShell(tmp) & " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(tmp)
      for tool in ["llvm-objcopy", "llvm-nm"]:
        let (output, code) = run("--from-source windows-x86_64", env)
        checkpoint output
        check code == 1
        check "'" & tool & "' not found: install LLVM tools" in output
        createSymlink(findExe("sh"), tmp / tool)

    # Seen to fail when the Linux deterministic archive modifier is omitted.
    # Seen to fail with PROJ_OBJECT_LIBRARIES_POSITION_INDEPENDENT_CODE omitted.
    test "Linux builds request deterministic archives and PIC for PROJ resources":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-linux-archives"))
      try:
        standIns(tmp)
        writeFile(tmp / "go", "")
        let build = "sh " & quoteShell(script) & " --from-source " & target
        let (output, code) = execCmdEx(withStandIns(tmp, "linux", build, tmp / "build"))
        checkpoint output
        require code == 0
        let calls = readFile(tmp / "ar-calls").splitLines
        check "rcsD libsqlite3.a" in calls
        check "rcsD libz.a" in calls
        for library in ["tiff", "proj"]:
          let flags = readFile(tmp / (library & ".configure")).splitLines
          for language in ["C", "CXX"]:
            let archive = "-DCMAKE_" & language & "_ARCHIVE_"
            check archive & "CREATE=<CMAKE_AR> qcD <TARGET> <LINK_FLAGS> <OBJECTS>" in
              flags
            check archive & "APPEND=<CMAKE_AR> qD <TARGET> <LINK_FLAGS> <OBJECTS>" in
              flags
            check archive & "FINISH=<CMAKE_RANLIB> -D <TARGET>" in flags
        let projFlags = readFile(tmp / "proj.configure").splitLines
        check "-DPROJ_OBJECT_LIBRARIES_POSITION_INDEPENDENT_CODE=ON" in projFlags
      finally:
        removeDir(tmp)

    test "the ps lock clock keeps a live lock across locales":
      let
        tmp = createTempDir("nimProjStatic-", "-ps-lock")
        root = tmp / "build"
        lock = root / "build.lock"
        copy = package(tmp / "pkg")
      defer:
        removeDir(tmp)
      standIns(tmp)
      fakeUname(tmp, "Darwin", "arm64")
      writeFile(copy, readFile(copy).replace("/proc/", "/no-proc/"))
      let ps = tmp / "bin" / "ps"
      writeFile(
        ps,
        """
#!/bin/sh
[ "$#" = 4 ] && [ "$1 $2 $3" = '-o lstart= -p' ] || exit 2
if [ "$LC_ALL" = C ]; then echo 'Jan  1'; else echo 'ene  1'; fi
""",
      )
      setFilePermissions(ps, {fpUserRead, fpUserWrite, fpUserExec})
      writeFile(
        tmp / "bin" / "sleep",
        "#!/bin/sh\nrm \"$STANDINS/build/build.lock/owner\"\n" &
          "rmdir \"$STANDINS/build/build.lock\"\n",
      )
      createDir(lock)
      writeFile(lock / "owner", $getCurrentProcessId() & " Jan_1\n")
      let (output, code) = execCmdEx(
        withStandIns(
          tmp,
          "lock",
          "env LC_ALL=test-locale timeout 60 sh " & quoteShell(copy) &
            " --download macos-aarch64",
          root,
        )
      )
      checkpoint output
      check code == 0
      check "another build is running" in output
      check "removing the lock" notin output

    test "macOS builds name their architecture and use Apple's archive rules":
      let tmp = createTempDir("nimProjStatic-", "-macos")
      defer:
        removeDir(tmp)
      standIns(tmp)
      fakeUname(tmp, "Darwin", "arm64")
      writeFile(tmp / "go", "")
      for (cpu, arch) in [("aarch64", "arm64"), ("x86_64", "x86_64")]:
        let
          mac = "macos-" & cpu
          root = tmp / cpu
          build =
            "env MACOSX_DEPLOYMENT_TARGET=10.15 ZERO_AR_DATE=0 timeout 60 sh " &
            quoteShell(script) & " --quiet --from-source " & mac
        for name in ["cc-calls", "ar-calls", "ar-dates"]:
          removeFile(tmp / name)
        let (output, code) = execCmdEx(withStandIns(tmp, "macos", build, root))
        checkpoint output
        require code == 0
        check "nimProjStatic-state: complete" in output
        let ccCalls = readFile(tmp / "cc-calls").splitLines
        check " -arch " & arch & " " in ccCalls[0]
        check "-DSQLITE_ENABLE_LOCKING_STYLE=0" in ccCalls[0].splitWhitespace
        check ccCalls[1].startsWith("-O2 ") # the host's SQLite executable
        check "-DSQLITE_ENABLE_LOCKING_STYLE=0" in ccCalls[1].splitWhitespace
        check " -arch " & arch & " " in ccCalls[2] # zlib
        check readFile(tmp / "ar-calls") == "rcs libsqlite3.a\nrcs libz.a\n"
        check readFile(tmp / "ar-dates") == "1\n1\n"
        for library in ["tiff", "proj"]:
          let flags = readFile(tmp / (library & ".configure"))
          check "-DCMAKE_OSX_ARCHITECTURES=" & arch in flags.splitLines
          check "_ARCHIVE_" notin flags
          check readFile(tmp / (library & ".deployment")) == "11.0\n"
        for (mode, message) in [
          ("--download", "== the sources are in "),
          ("--where", "nimProjStatic-state: complete"),
        ]:
          let command = "timeout 60 sh " & quoteShell(script) & " " & mode & " " & mac
          let (answer, status) = execCmdEx(withStandIns(tmp, "macos", command, root))
          checkpoint answer
          check status == 0
          check message in answer

    # Seen to fail with 3.16 in build.sh's missing-CMake message.
    test "missing CMake names the version PROJ requires":
      let tmp = createTempDir("nimProjStatic-", "-cmake")
      try:
        for name in ["sh", "dirname", "uname", "mkdir"]:
          createSymlink(findExe(name), tmp / name)
        let env =
          "PATH=" & quoteShell(tmp) & " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(tmp)
        let (output, code) = run("--from-source " & target, env)
        checkpoint output
        check code == 1
        check "'cmake' not found: install CMake 3.22.1 or newer" in output
        createDir(tmp / "bin")
        fakeUname(tmp, "Darwin", "x86_64")
        let (macOutput, macCode) = run(
          "--from-source",
          "PATH=" & quoteShell(tmp / "bin") & ":" & quoteShell(tmp) &
            " NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(tmp),
        )
        checkpoint macOutput
        check macCode == 1
        check "'cmake' not found: install CMake 3.22.1 or newer (brew install cmake)" in
          macOutput
      finally:
        removeDir(tmp)

    # Seen to fail with the source-tool check before the archive attempt.
    test "a finished archive installs without source build tools":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt"))
      defer:
        removeDir(tmp)
      let f = prebuiltFixture(tmp)
      removeFile(f.tools / "cmake")
      createDir(f.outDir / "include")
      writeFile(f.outDir / "keep", "user file")
      writeFile(f.outDir / "include" / "keep.h", "user header")
      let
        (before, beforeCode) = f.call("--where")
        beforeLines = before.strip.splitLines
      checkpoint before
      require beforeCode == 0 and beforeLines.len == 4
      check beforeLines[1] == "nimProjStatic-state: missing"
      check beforeLines[2] ==
        "nimProjStatic-log: " & f.root / ("build-" & target & ".log")
      check beforeLines[3] == "nimProjStatic-archive: " & f.archive
      check f.call("--stamp") == run("--stamp " & target)
      let (source, sourceCode) = f.call("--where --from-source")
      check sourceCode == 0
      check "nimProjStatic-archive: none (--from-source requested)" in source

      let (downloadOnly, downloadCode) = f.call("--download")
      checkpoint downloadOnly
      require downloadCode == 0
      check "the sources are in" in downloadOnly
      check not fileExists(f.root / "downloads" / f.archive)
      check not fileExists(f.outDir / "BUILD-INFO")

      let (output, code) = f.call("--quiet", shell = "bash")
      checkpoint output
      require code == 0
      check "nimProjStatic-state: complete" in output
      check f.archive & " " & f.sum & "\n" == readFile(f.outDir / "PREBUILT")
      for file in ["LICENSE", "THIRD-PARTY.md"]:
        check readFile(f.outDir / file) == readFile(testsDir.parentDir / file)
      check "user file" == readFile(f.outDir / "keep")
      check "user header" == readFile(f.outDir / "include" / "keep.h")
      check not fileExists(tmp / "builds")

    # Seen to fail with the checksum error's exit removed or source needs in the compiler error.
    test "received bytes with the wrong checksum stop the build":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-checksum"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        archive = f.mirror / f.archive
      var bytes = readFile(archive)
      bytes[0] = char(ord(bytes[0]) xor 1)
      writeFile(archive, bytes)
      let
        got = sha256(archive)
        (output, code) = f.call()
      checkpoint output
      require code == 1
      for text in [archive, got, f.sum, "nothing was installed", "--from-source"]:
        check text in output
      check not fileExists(f.outDir / "BUILD-INFO")
      check not dirExists(f.outDir / "lib")
      check not fileExists(f.root / "downloads" / (f.archive & ".part"))
      check not fileExists(tmp / "builds")
      check "building from source" notin output

      let (compile, compileCode) = execCmdEx(
        f.environment() & "timeout 60 " &
          compileCommand(
            tmp, "checksum", f.script, "-d:nimProjStaticDir=" & quoteShell(f.outDir)
          )
      )
      checkpoint compile
      check compileCode == 0 # the probe prints resolveNative's compile-time error
      check "downloading " & f.archive & ", about 6 MB, checked by SHA-256" in compile
      check "getting the native PROJ failed" in compile
      check "Needs: CMake" notin compile
      check "The end of the build log:" in compile
      check "SHA-256 " & got & ", expected " & f.sum in compile
      check "nothing was installed" in compile
      check not fileExists(tmp / "builds")

    # Seen to fail when a missing archive ends the build, and without the tool check
    # after the fallback, or with the compiler's fallback check removed.
    test "an archive that could not be downloaded falls back to the sources":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-missing"))
      defer:
        removeDir(tmp)
      let f = prebuiltFixture(tmp)
      removeFile(f.tools / "cmake")
      removeFile(f.mirror / f.archive)
      let
        reason = f.archive & " could not be downloaded"
        (noTools, noToolsCode) = f.call()
      checkpoint noTools
      check noToolsCode == 1
      check reason & ": building from source" in noTools
      check "'cmake' not found: install CMake 3.22.1 or newer (" & reason & ")" in
        noTools
      let (compile, compileCode) = execCmdEx(
        f.environment() & "timeout 60 " & compileCommand(tmp, "fallback", f.script, "")
      )
      checkpoint compile
      check compileCode == 0
      check "Needs: CMake (3.22.1+)" in compile
      check reason & ": building from source" in compile
      let (output, code) = f.call(withBuildTools = true)
      checkpoint output
      require code == 0
      check output.count(reason & ": building from source") == 1
      check "nimProjStatic-state: complete" in output
      check "build\n" == readFile(tmp / "builds")
      check not fileExists(f.outDir / "PREBUILT")

    # Seen to fail when the PREBUILT check is missing or unconditional, or with
    # --from-source omitted from --where, --quiet or the hand-run command.
    test "the compiler only reuses an installed archive without FromSource":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-from-source"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        marker = f.outDir / "PREBUILT"
        given = "-d:nimProjStaticDir=" & quoteShell(f.outDir)
        fromSource = " -d:nimProjStaticFromSource"
        noAuto = " -d:nimProjStaticNoAutoBuild"
        timeout = quoteShell(findExe("timeout")) & " 60 "
        buildEnv = f.environment(withBuildTools = true)

      let (installed, installedCode) = f.call()
      checkpoint installed
      require installedCode == 0 and fileExists(marker)

      proc compile(name, flags, env: string): string =
        let (output, code) =
          execCmdEx(env & timeout & compileCommand(tmp, name, f.script, given & flags))
        checkpoint output
        check code == 0
        result = output

      let reuse = compile("reuse", noAuto, "PATH=" & quoteShell(tmp / "no-shell") & " ")
      check "dir=" & f.outDir & "\nerror=\n" in reuse
      let refused = compile("refused", fromSource & noAuto, buildEnv)
      check "no finished build of this recipe" in refused
      check "run `sh " & quoteShell(f.script) & " --from-source " & target & " " &
        quoteShell(f.outDir) & "` once" in refused
      require fileExists(marker)

      let rebuilt = compile("rebuilt", fromSource, buildEnv)
      check "building from source (--from-source requested): a few minutes, needs CMake" in
        rebuilt
      check "dir=" & f.outDir & "\nerror=\n" in rebuilt
      check fileExists(tmp / "builds")
      check not fileExists(marker)

    # Seen to fail when the compiler ignores -d:nimProjStaticNoAutoBuild.
    test "the compiler only asks where with NoAutoBuild":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-no-auto-build"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        called = tmp / "download-called"
      for tool in ["curl", "wget"]:
        writeFile(
          tmp / "bin" / tool, "#!/bin/sh\ntouch " & quoteShell(called) & "\nexit 1\n"
        )
      let (output, code) = execCmdEx(
        f.environment(withBuildTools = true) & "timeout 60 " &
          compileCommand(tmp, "noautobuild", f.script, "-d:nimProjStaticNoAutoBuild")
      )
      checkpoint output
      check code == 0
      check "no finished build of this recipe" in output
      check not fileExists(called)
      check not fileExists(f.root / target / "BUILD-INFO")

    # Seen to fail with the BUILD-INFO move before the libraries and PREBUILT,
    # and with the removal of the interrupted staging directory omitted.
    test "an interrupted install is missing until the stamp is moved into place":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-interrupted"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        mv = f.tools / "mv"
      removeFile(mv)
      writeFile(
        mv,
        """
#!/bin/sh
case $* in
  *"/prebuilt.part/"*"/BUILD-INFO"*)
    # All the files must be in place when the build tries to install the stamp.
    out=${3%/*}
    if [ ! -f "$out/PREBUILT" ] || [ ! -f "$out/lib/libproj.a" ]; then
      echo "stamp moved before the files"
      exit 8
    fi
    echo "interrupted before the stamp"
    exit 7 ;;
esac
exec /bin/mv "$@"
""",
      )
      setFilePermissions(mv, {fpUserRead, fpUserExec})
      let (output, interrupted) = f.call()
      checkpoint output
      check interrupted == 7
      check "interrupted before the stamp" in output
      let (where, missing) = f.call("--where")
      checkpoint where
      check missing == 0
      check "nimProjStatic-state: missing" in where
      removeFile(mv)
      createSymlink(findExe("mv"), mv)
      removeFile(f.mirror / f.archive) # the checked copy in downloads/ is enough
      let (retry, code) = f.call()
      checkpoint retry
      require code == 0
      check "nimProjStatic-state: complete" in retry
      check not dirExists(f.outDir / "prebuilt.part")
      check not fileExists(tmp / "builds")

    # Seen to fail without the glibc floor or a successful getconf, and without
    # the checks for tar or gzip.
    test "Linux archives need glibc 2.28, tar and gzip":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-glibc"))
      defer:
        removeDir(tmp)
      let f = prebuiltFixture(tmp)
      for libc in ["glibc 2.27", "musl 1.2.5", "glibc 2.28 extra", "fail"]:
        let (output, code) = f.call("--where", glibc = libc)
        checkpoint libc & " " & output
        check code == 0
        check "nimProjStatic-archive: none (needs glibc 2.28 or newer)" in output
      for tool in ["tar", "gzip"]:
        removeFile(f.tools / tool)
        let (output, code) = f.call("--where")
        checkpoint output
        check code == 0
        check "nimProjStatic-archive: none (needs tar and gzip)" in output
        createSymlink(findExe(tool), f.tools / tool)
      let (where, whereCode) = f.call("--where", glibc = "glibc 2.28")
      checkpoint where
      check whereCode == 0
      check "nimProjStatic-archive: " & f.archive in where
      let (output, code) = f.call(withBuildTools = true, glibc = "glibc 2.27")
      checkpoint output
      check code == 0
      check "building from source (needs glibc 2.28 or newer)" in output
      check "build\n" == readFile(tmp / "builds")
      check not fileExists(f.outDir / "PREBUILT")

    # Seen to fail with the recipe left out of the table lookup.
    test "changing the recipe leaves the earlier archive unused":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-recipe"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        (stamp, stampCode) = f.call("--stamp")
      require stampCode == 0
      let
        recipe = stamp.value("recipe=")
        next = $(parseInt(recipe) + 1)
      writeFile(
        f.script, readFile(f.script).replace("RECIPE=" & recipe, "RECIPE=" & next)
      )
      let (where, whereCode) = f.call("--where")
      checkpoint where
      check whereCode == 0
      check "nimProjStatic-archive: none (no archive for recipe " & next & ")" in where
      let (output, code) = f.call(withBuildTools = true)
      checkpoint output
      check code == 0
      check "building from source" notin output
      check f.archive notin output
      check "recipe=" & next & "\n" in readFile(f.outDir / "BUILD-INFO")
      check "build\n" == readFile(tmp / "builds")
      check not fileExists(f.outDir / "PREBUILT")

    # Seen to fail without the stamp comparison, the checks for both licence files,
    # or the tar error check.
    test "a verified archive must unpack and hold the current stamp":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-prebuilt-stamp"))
      defer:
        removeDir(tmp)
      let
        f = prebuiltFixture(tmp)
        (stamp, stampCode) = f.call("--stamp")
      require stampCode == 0
      let pin = stamp.value("sqlite-sha256=")
      writeFile(f.script, readFile(f.script).replace(pin, repeat('0', pin.len)))
      let (wrongStamp, stampFailure) = f.call()
      checkpoint wrongStamp
      check stampFailure == 1
      check "does not hold a complete build for this stamp; nothing was installed" in
        wrongStamp
      check not fileExists(f.outDir / "BUILD-INFO")
      check not dirExists(f.outDir / "lib")
      check not fileExists(f.outDir / "PREBUILT")

      let tar = f.tools / "tar"
      removeFile(tar)
      writeFile(f.script, readFile(f.script).replace(repeat('0', pin.len), pin))
      # Simulate tar failing after extraction, or an archive missing a licence file.
      for (problem, afterTar) in [
        ("tar", "exit 1"),
        ("LICENSE", "rm \"$4\"/*/LICENSE"),
        ("THIRD-PARTY.md", "rm \"$4\"/*/THIRD-PARTY.md"),
      ]:
        writeFile(tar, "#!/bin/sh\n/bin/tar \"$@\" || exit\n" & afterTar & "\n")
        setFilePermissions(tar, {fpUserRead, fpUserWrite, fpUserExec})
        let (badTar, tarFailure) = f.call()
        checkpoint problem & " " & badTar
        check tarFailure == 1
        check "does not hold a complete build for this stamp; nothing was installed" in
          badTar
        check not fileExists(f.outDir / "BUILD-INFO")
        check not dirExists(f.outDir / "lib")
        check not fileExists(f.outDir / "PREBUILT")
      check not fileExists(tmp / "builds")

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
        check fileExists(root / "downloads" / "zlib-1.4.tar.gz")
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
    # Seen to fail with the old progress and failure messages, or with 3.16 in the error.
    # Seen to fail with the root skip disabled: the cache log was missing and the
    # compiler named the package log instead.
    test "the compiler names the log written by a first build":
      const version = "9.9.1"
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
              "-d:nimProjStaticFromSource"
            else:
              "-d:nimProjStaticFromSource -d:nimProjStaticDir=" & quoteShell(outDir)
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
          check "building from source (--from-source requested): a few minutes, needs CMake" in
            output
          check "getting the native PROJ failed. Needs: CMake (3.22.1+)" in output
          check "for Windows. See " & NativeBuildGuide & ". The end of the build log:" in
            output
      finally:
        discard execCmdEx("chmod -R u+w " & quoteShell(tmp))
        removeDir(tmp)

    # Seen to fail with each unsupported compiler or CPU check removed, and
    # with the C runtime libraries omitted for GCC, in another order, or applied to
    # every compiler, with -u pthread_create removed, or with -lgcc_eh in a C link.
    test "Windows compiler checks and linker flags follow the toolchain":
      let tmp = createTempDir("nimProjStatic-", "-windows-guide")
      try:
        let
          program = tmp / "p.nim"
          finished = tmp / "finished"
          cache = tmp / "cache"
          (stamp, stampCode) = run("--stamp windows-x86_64")
        require stampCode == 0
        createDir(finished / "lib")
        createDir(finished / "include")
        writeFile(finished / "BUILD-INFO", stamp)
        for lib in ["proj", "tiff", "z", "sqlite3"]:
          writeFile(finished / "lib" / ("lib" & lib & ".a"), "")
        for header in ["proj.h", "geodesic.h"]:
          writeFile(finished / "include" / header, "")
        writeFile(program, "import nimProjStatic\n")
        for action in [
          "c --compileOnly --genScript", "cpp --compileOnly --genScript", "check"
        ]:
          for (cpu, cc, message) in [
            ("amd64", "vcc", "vcc is unsupported for Windows"),
            ("amd64", "clang_cl", "clang-cl is unsupported for Windows"),
            ("i386", "gcc", "32-bit Windows is unsupported. Use the 64-bit Nim"),
            ("amd64", "gcc", ""),
            ("amd64", "clang", ""),
          ]:
            let (output, code) = execCmdEx(
              quoteShell(getCurrentCompilerExe()) & " " & action &
                " --skipParentCfg --hints:off --os:windows --cpu:" & cpu & " --cc:" & cc &
                " -d:nimProjStaticNoAutoBuild -d:nimProjStaticDir=" &
                quoteShell(finished) & " --nimcache:" & quoteShell(cache) & " --path:" &
                quoteShell(testsDir.parentDir / "src") & " " & quoteShell(program)
            )
            checkpoint output
            if message.len > 0:
              check code != 0
              check message in output
            else:
              require code == 0
              if action != "check":
                let link = readFile(cache / "compile_p.bat")
                check "-lshell32 -lole32" in link
                check "-lc++" notin link
                check ("-lucrt" in link) == (cc == "gcc")
                if cc == "gcc":
                  check " -Wl,-u,pthread_create -l:libpthread.a -lucrt -lmingwex -lmingw32 -lucrt" in
                    link
                check "-lgcc_eh" notin link
      finally:
        removeDir(tmp)

    test "--stamp answers everywhere; Linux and macOS builds need a matching host":
      # `uname` is a stand-in, so that this holds on every host. Seen to fail
      # with `[ "$mode" != stamp ] &&` taken out of build.sh, and with the
      # refusal taken out.
      let tmp = createTempDir("nimProjStatic-", "-hosts")
      try:
        standIns(tmp)
        writeFile(tmp / "go", "") # a build that is let through ends at once
        let
          copy = package(tmp / "pkg")
          (windows, windowsCode) = run("--stamp windows-x86_64")
        require windowsCode == 0
        for (system, machine) in [
          ("Linux", "x86_64"),
          ("Linux", "aarch64"),
          ("Darwin", "arm64"),
          ("Darwin", "x86_64"),
        ]:
          fakeUname(tmp, system, machine)
          let
            arch = if machine == "arm64": "aarch64" else: machine
            here = system & " " & arch

          proc call(args: string): (string, int) =
            execCmdEx(
              withStandIns(
                tmp,
                "call",
                "timeout 60 sh " & quoteShell(copy) & " --from-source " & args,
                root = tmp / "root",
              )
            )

          let (defaultStamp, defaultCode) = call("--stamp")
          check defaultCode == 0
          let defaultTarget = (if system == "Darwin": "macos-" else: "linux-") & arch
          check defaultStamp == windows.replace("windows-x86_64", defaultTarget)
          let (whereOutput, whereCode) = call("--where")
          check whereCode == 0
          check whereOutput.value("nimProjStatic-dir:") == tmp / "root" / defaultTarget

          for target in [
            "linux-x86_64", "linux-aarch64", "windows-x86_64", "macos-aarch64",
            "macos-x86_64",
          ]:
            let (stamp, code) = call("--stamp " & target)
            check code == 0
            check stamp == windows.replace("windows-x86_64", target)
            if target.startsWith("linux-") and
                (system != "Linux" or target != "linux-" & arch):
              for mode in ["", "--quiet ", "--download ", "--where "]:
                let (output, refused) = call(mode & target)
                check refused == 2
                check output ==
                  "error: " & target & " can only be built on a " & target &
                  " host (this one: " & here & ")\n"
            if target.startsWith("macos-") and system != "Darwin":
              for mode in ["", "--quiet ", "--download ", "--where "]:
                let (output, refused) = call(mode & target)
                check refused == 2
                check output ==
                  "error: " & target & " can only be built on macOS" & " (this one: " &
                  here & ")\n"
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
    # Seen to fail with the refusal's old words, "no native PROJ build": the stale recipe cases.
    # Seen to fail with RECIPE left at 7.
    # Seen to fail with the old source-build progress message.
    # Seen to fail with the geodesic.h check removed from either completion check:
    # --where reported complete, or an explicit directory compiled without the header.
    test "the compile-time stamp matches --stamp for each target":
      let tmp = createTempDir("nimProjStatic-", "-stamp")
      try:
        let
          finished = tmp / "finished"
          requiredFiles = [
            "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
            "include/proj.h", "include/geodesic.h",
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
        check stamp.value("recipe=") == "9"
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

        add("target stamp", stamp, flags = " -d:nimProjStaticFromSource", calls = "")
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
        let recipe8 = stamp.replace("recipe=9", "recipe=8")
        add(
          "recipe 8 refused",
          recipe8,
          fails = true,
          says = @["no finished build of this recipe for " & target],
        )
        add(
          "recipe 8 refused in the default folder",
          recipe8,
          override = false,
          fails = true,
          says = @["no finished build of this recipe for " & target],
        )
        add(
          "recipe 8 refused for windows",
          windowsStamp.replace("recipe=9", "recipe=8"),
          flags = " -d:nimProjStaticNoAutoBuild --os:windows --cpu:amd64 --cc:clang",
          fails = true,
          says = @["no finished build of this recipe for windows-x86_64"],
        )
        add(
          "recipe 8 rebuilt",
          recipe8,
          flags = "",
          calls = "--where\n--quiet\n",
          says = @[
            "building from source (no archive for recipe " & stamp.value("recipe=") &
              "): a few minutes, needs CMake"
          ],
        )
        let crlf = stamp.replace("\n", "\r\n")
        add(
          "nim check with stale stamp",
          crlf,
          flags = " -d:nimProjStaticFromSource -d:nimProjStaticNoAutoBuild",
          action = "check",
          calls = "",
        )
        add("rebuild", crlf, flags = "", calls = "--where\n--quiet\n")
        for f in requiredFiles:
          add("missing " & f.extractFilename, stamp, fails = true, missing = f)
        add(
          "no BUILD-INFO",
          "",
          fails = true,
          says = @["no finished build of this recipe for " & target],
        )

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

        let (where, whereCode) = run(
          "--where " & target & " " & quoteShell(folder("missing geodesic.h")),
          "NIMPROJSTATIC_BUILD_ROOT=" & quoteShell(tmp),
        )
        check whereCode == 0
        check where.value("nimProjStatic-state:") == "missing"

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
          "include/proj.h", "include/geodesic.h",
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
          "include/proj.h", "include/geodesic.h",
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
    test "the hint of no finished build names the build root":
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
            copiedScript.escape & ", " & target.escape & ", \"9.9.1\")\n" &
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
          check "no finished build of this recipe" in output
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

    # Seen to fail, one at a time, with: OUTDIR's lock not taken (three builds ran
    # at once); taken only when OUTDIR is given; named by OUTDIR as written (`pwd`
    # without -P); taken by --download too (124, timed out); not removed at the end.
    # Seen to fail with geodesic.h omitted from the installed header copy.
    test "builds of several packages into one output folder take turns":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-outdir"))
      var running: seq[Process]
      try:
        standIns(tmp)
        let
          scripts = [package(tmp / "a"), package(tmp / "b"), package(tmp / "c")]
          output = tmp / "b" / "build" / target # b's own, which a and c name
          link = tmp / "link"
        createDir(output)
        createSymlink(output, link)
        proc byHand(script, args: string): string =
          "sh " & quoteShell(script) & " --from-source " & args

        running.add start(
          tmp,
          "a",
          withStandIns(
            tmp, "a", byHand(scripts[0], target & " " & quoteShell(link & "/"))
          ),
        )
        waitUntil lineCount(tmp / "builds") == 1
        running.add start(tmp, "b", withStandIns(tmp, "b", byHand(scripts[1], target)))
        running.add start(
          tmp,
          "c",
          withStandIns(
            tmp,
            "c",
            compileCommand(
              tmp, "c", scripts[2], "-d:nimProjStaticDir=" & quoteShell(output)
            ),
          ),
        )
        # Both wait, or build beside the first one.
        waitUntil lineCount(tmp / "builds") > 1 or
          (lineCount(tmp / "b.polls") > 0 and lineCount(tmp / "c.polls") > 0)
        check lineCount(tmp / "builds") == 1

        # Neither of these writes into the output folder: they do not wait.
        let d = package(tmp / "d")
        for (mode, says) in {
          "--download": "== the sources are in ",
          "--where": "nimProjStatic-state: missing",
        }:
          let (o, code) = execCmdEx(
            withStandIns(
              tmp,
              "d",
              "timeout 30 " & byHand(d, mode & " " & target & " " & quoteShell(output)),
            )
          )
          checkpoint o
          check code == 0
          check says in o

        writeFile(tmp / "go", "")
        for i, name in ["a", "b", "c"]:
          let code = running[i].waitForExit
          let o = readFile(tmp / name & ".out")
          checkpoint name & ": " & o
          check code == 0
          check ("== done" in o) == (name == "a")
        check fileExists(output / "include" / "geodesic.h")
        check "another build is running in " & output in readFile(tmp / "b.out")
        check "dir=" & output & "\nerror=\n" in readFile(tmp / "c.out")
        check lineCount(tmp / "builds") == 1
        check locksIn(tmp) == newSeq[string]()
      finally:
        stop(running)
        removeDir(tmp)

    # Seen to fail, for either lock, with `stale` always false (nobody built) and
    # with the lock removed without LOCK.reap and the second look (both built).
    test "two builds wait for one that is killed: one builds, the other finds it":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-killed"))
      var running: seq[Process]
      try:
        # The same at once for the lock of a build folder and that of an OUTDIR.
        for kind in ["root", "outdir"]:
          let dir = tmp / kind
          standIns(dir)
          for name in ["holder", "one", "two"]:
            let
              root =
                if kind == "root":
                  dir / "root"
                else:
                  dir / name
              outDir =
                if kind == "root":
                  ""
                else:
                  " " & quoteShell(dir / "out")
            running.add start(
              dir,
              name,
              withStandIns(
                dir,
                name,
                "sh " & quoteShell(script) & " --from-source " & target & outDir,
                root,
              ),
            )
            if name == "holder":
              waitUntil lineCount(dir / "builds") == 1
        for i, kind in ["root", "outdir"]:
          let
            dir = tmp / kind
            holder = running[3 * i]
          waitUntil lineCount(dir / "one.polls") > 0 and lineCount(dir / "two.polls") > 0
          holder.kill
          discard holder.waitForExit # else a zombie, which still has its pid
        for i, kind in ["root", "outdir"]:
          let dir = tmp / kind
          proc polls(): int =
            lineCount(dir / "one.polls") + lineCount(dir / "two.polls")

          # One has taken over; the other looks again while that one builds.
          waitUntil lineCount(dir / "builds") > 1
          let before = polls()
          waitUntil lineCount(dir / "builds") > 2 or polls() > before + 2
          writeFile(dir / "go", "")
          var built = 0
          for j, name in ["one", "two"]:
            let code = running[3 * i + 1 + j].waitForExit
            let o = readFile(dir / name & ".out")
            checkpoint kind & " " & name & ": " & o
            check code == 0
            check o.value("nimProjStatic-state:") == "complete"
            if "== done" in o:
              inc built
          let output =
            if kind == "root":
              dir / "root" / target
            else:
              dir / "out"
          check fileExists(output / "include" / "geodesic.h")
          check built == 1
          check lineCount(dir / "builds") == 2 # the killed one's, and one more
          # The killed one's own build folder, where nobody waited, keeps its lock
          # until the next build there.
          check locksIn(dir) ==
            (if kind == "root": @[] else: @[dir / "holder" / "build.lock"])
      finally:
        stop(running)
        removeDir(tmp)

    # Seen to fail, one at a time, with: the mkdir of a name of its own left out of
    # `take` (timed out, waiting); it tried only when there is no lock ("a build
    # gone"); an OUTDIR lock named build.lock ("OUTDIR named build"); the end of the
    # log printed whenever --quiet fails (an older log); the owner's write not
    # checked ("full, unsigned"); and, as a user whom the permissions bind, no lock
    # inside OUTDIR ("own OUTDIR"), OUTDIR not checked ("read-only OUTDIR"), and the
    # error of either `mkdir -p` left to mkdir ("no root", "no OUTDIR").
    test "a folder that cannot be written is named at once":
      let tmp = expandFilename(createTempDir("nimProjStatic-", "-unwritable"))
      try:
        standIns(tmp)
        writeFile(tmp / "go", "")
        # A full disk: a mkdir that makes no folder with $FULL in its name.
        createDir(tmp / "full")
        writeFile(
          tmp / "full" / "mkdir",
          """
#!/bin/sh
case $* in *"$FULL"*) echo "mkdir: No space left on device" >&2; exit 1 ;; esac
/bin/mkdir "$@" || exit
# As full once the lock is made: its owner cannot be written.
case $FULL$1 in owner*/build.lock) /bin/mkdir "$1/owner" ;; esac
""",
        )
        setFilePermissions(tmp / "full" / "mkdir", {fpUserRead, fpUserExec})
        proc full(name: string): string =
          "env PATH=" & quoteShell(tmp / "full") & ":" & quoteShell(tmp / "bin") &
            ":\"$PATH\" FULL=" & name & " "

        proc folder(path: string): string =
          result = tmp / path
          createDir(result)

        proc byHand(args: string, outDir = ""): string =
          result = "sh " & quoteShell(script) & " --from-source " & args & " " & target
          if outDir.len > 0:
            result.add " " & quoteShell(outDir)

        var names, commands, refused: seq[string]
        proc add(name, root, command: string, refuses = "", prefix = "") =
          # refuses: the folder that the error names; "" when the build succeeds.
          names.add name
          refused.add refuses
          commands.add withStandIns(tmp, name, prefix & "timeout 60 " & command, root)

        # Each case has a root of its own: they run side by side.
        for (name, args) in {
          "full": "--quiet", "full, unsigned": "--quiet", "full, download": "--download"
        }:
          let root = folder("root of " & name)
          writeFile(root / ("build-" & target & ".log"), "an older log")
          let what = if name == "full, unsigned": "owner" else: "build.lock"
          add(name, root, byHand(args), root, full(what))
        let compiled = folder("compiled root")
        add(
          "full_compile",
          compiled,
          compileCommand(tmp, "full_compile", script, ""),
          compiled,
          full("build.lock"),
        )
        add(
          "full OUTDIR",
          tmp / "r0",
          byHand("--quiet", tmp / "beside" / "out"),
          tmp / "beside",
          full(".build.lock"),
        )
        let gone = folder("gone root")
        createDir(gone / "build.lock")
        writeFile(gone / "build.lock" / "owner", "999999 1")
        add("full, a build gone", gone, byHand(""), gone, full("build.lock."))
        # OUTDIR's lock would be the build folder's own, were it build.lock too.
        add("OUTDIR named build", tmp / "named", byHand("", tmp / "named" / "build"))

        let readOnly = folder("read-only")
        discard folder("read-only/given")
        let outDir = folder("read-only out")
        for path in [readOnly, outDir]:
          setFilePermissions(path, {fpUserRead, fpUserExec})
        if execCmd("test -w " & quoteShell(readOnly)) == 0:
          echo "Skipping the read-only folders: this user writes into them"
        else:
          add("read-only root", readOnly, byHand(""), readOnly)
          add("no root", readOnly / "root", byHand(""), readOnly / "root")
          add("read-only OUTDIR", tmp / "r1", byHand("", outDir), outDir)
          add("no OUTDIR", tmp / "r2", byHand("", readOnly / "out"), readOnly / "out")
          # A folder of the user's own in one that is not.
          add("own OUTDIR", tmp / "r3", byHand("", readOnly / "given"))

        for i, (output, code) in sideBySide(commands, tmp):
          checkpoint names[i] & ": " & output
          if refused[i].len > 0:
            check "error: cannot write in the folder " & refused[i] & ": " in output
            check "another build is running" notin output
            check "an older log" notin output
            check (code == 0) == (names[i] == "full_compile") # it prints the error
          else:
            check code == 0
            check "nimProjStatic-state: complete" in output
        removeDir(gone / "build.lock")
        check locksIn(tmp) == newSeq[string]()
      finally:
        for path in ["read-only", "read-only out"]:
          if dirExists(tmp / path):
            setFilePermissions(tmp / path, {fpUserRead, fpUserWrite, fpUserExec})
        removeDir(tmp)
