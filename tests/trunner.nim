## The test runner itself: a copy of tests/tester.nim in a temporary folder runs small files
## written there, none of which imports the package.
##
## Seen to fail with each of these changed in tester.nim alone: a failure counted as a pass;
## the hung file not killed; the compile result not judged; an unknown name accepted; the
## lines printed after the last file; no handler for SIGINT, SIGTERM and SIGHUP; the running
## groups not killed; a file's process group not killed; the temporary folder kept; the
## wrapper's input left open; `quit` for either `exitnow`; `Runs alone` files run with the
## others; `--os:` of another system not implying --compile-only; the OSError of the
## temporary folder not caught; a stop without SIGTERM first (the file's own cleanup does
## not run); a stop that leaves a group which ignores SIGTERM; `--stop` not read; a SIGHUP
## handler set although SIGHUP was ignored; a reject file that compiles or fails with another
## text; on Linux, a program loading libtiff (a small fake one) not refused; a process left alive
## with the final killTrees gone, which fails the three signal tests by name; a folder left
## behind by a run with every file passing, with its removeTmp gone, which fails the cross run.
## Not held by any test: the memory room (the spare memory that holds back files) when
## memory is short, a full disk, and a process group seen gone never being checked again.
## Nor what only Windows has, as this file is not run there: `taskkill` for a hung file, and
## objdump's `DLL Name:` lines, which tell a program that loads a foreign library.
## The Mac ones were not tried on the Mac by removing them: otool's heading, a canonical
## temporary folder, and the SKIP of files checked only on Linux.
## The runners started here get `--stop:1`, and no file sleeps longer than its test needs: for a
## stop that begins with SIGTERM and waits the default 5 s, they have stopped their own files
## before its SIGKILL.
## Not on Windows: signals, and process numbers.

when not defined(windows):
  import std/[os, osproc, posix, sequtils, streams, strtabs, strutils, unittest]

  let
    base = getTempDir() / "trunner-" & $getCurrentProcessId()
    tests = base / "tests"
    tmp = base / "tmp" ## the TMPDIR of the runner under test
    runner = base / "tester"
  removeDir(base)
  createDir(tests / "data" / "grids")
  createDir(base / "src")
  createDir(tmp)
  # A file started under nohup inherits "ignored", and so would the runners started here.
  signal(SIGHUP, SIG_DFL)
  writeFile(tests / "data" / "grids" / "us_noaa_conus.tif", "only copied")
  copyFile(currentSourcePath().parentDir / "tester.nim", tests / "tester.nim")

  proc source(name, text: string) =
    writeFile(tests / name & ".nim", text)

  source "tcrs", "" # the module the runner's nimcheck entry is about
  source "tfail", "quit \"this one fails\", 3\n"
  source "tcrash",
    """
import std/posix
signal(SIGUSR1, SIG_DFL)
discard kill(getpid(), SIGUSR1)
"""
  source "tbroken", "let x: int = \"broken compile fixture\"\n"
  source "tinput", "doAssert stdin.readAll == \"\"\n"
  # A stop sends SIGTERM first: this one writes its marker when it gets it, then ends.
  let cleaned = base / "cleaned"
  source "tcleanup",
    """
import std/[os, posix]
onSignal(SIGTERM):
  writeFile($1, "cleaned up")
  quit(0)
sleep(20_000)
""" %
      [cleaned.escape]
  # Does not end at SIGTERM, only at the SIGKILL after the stop's limit. 4 s after SIGTERM it
  # writes a file: a limit of 1 s kills it before that, the default of 5 s would not.
  let
    ignorePidFile = base / "ignorepid"
    lateFile = base / "late"
  source "tignore",
    """
import std/[os, posix]
var asked {.volatile.} = false
onSignal(SIGTERM):
  asked = true
writeFile($1 & ".new", $$getpid())
moveFile($1 & ".new", $1)
for _ in 1 .. 320:
  sleep(50)
  if asked:
    asked = false
    sleep(4000)
    writeFile($2, "still here")
""" %
      [ignorePidFile.escape, lateFile.escape]
  # Runs until the test lets it end.
  let
    waitingFile = base / "waiting"
    goFile = base / "go"
  source "twait",
    """
import std/os
writeFile($1, "")
for _ in 1 .. 400:
  if not fileExists($2):
    sleep(50)
doAssert fileExists($2)
""" %
      [waitingFile.escape, goFile.escape]
  # Reject files: one that compiles, one that fails with another text.
  createDir(tests / "reject")
  # Compiles, but its warning carries the expected text: only the exit code can refuse it.
  writeFile(
    tests / "reject" / "rcompiles.nim",
    "## Expect: a warning says this\n{.warning: \"a warning says this\".}\necho \"it compiles\"\n",
  )
  writeFile(
    tests / "reject" / "rother.nim",
    "## Expect: a text no compiler says\nlet x: int = \"no\"\n",
  )
  when defined(linux) or defined(macosx):
    # This library is small enough to build here, and ldd or otool names it.
    const libName = when defined(macosx): "libtiff.dylib" else: "libtiff.so.9"
    let libDir = base / "lib"
    createDir(libDir)
    writeFile(base / "tiff.c", "int tiffVersion(void) { return 9; }\n")
    block:
      let flags =
        when defined(macosx):
          @["-dynamiclib"]
        else:
          @["-shared", "-fPIC"]
      let (output, code) = execCmdEx(
        quoteShellCommand(@["cc"] & flags & @["-o", libDir / libName, base / "tiff.c"])
      )
      doAssert code == 0, output
    let link =
      when defined(macosx):
        quoteShell(libDir / libName)
      else:
        "-L" & quoteShell(libDir) & " -l:" & libName
    source "tlibtiff",
      "{.passL: " & link.escape & ".}\n" & """
proc tiffVersion(): cint {.importc.}
echo tiffVersion()
"""
  # Its own number, the wrapper's and a child's, written when all of them are there.
  let pidFile = base / "pids"
  source "tsleep",
    """
import std/[os, posix]
let child = fork()
doAssert child >= 0
if child == 0:
  discard posix.sleep(90)
  exitnow(0)
writeFile($1 & ".new", $$getpid() & " " & $$getppid() & " " & $$child)
moveFile($1 & ".new", $1)
sleep(90_000)
""" %
      [pidFile.escape]
  # Each fails if the normal timeout case has not cleaned up or the other is running.
  for name in ["talone1", "talone2"]:
    source name,
      """
## Runs alone: the other one must not run too.
import std/[os, posix]
doAssert fileExists($2), "the normal files are still running"
doAssert mkdir($1, 0o700) == 0, "another file is running"
sleep(1000)
removeDir($1)
""" %
        [(base / "busy").escape, cleaned.escape]

  block build:
    let (output, code) = execCmdEx(
      quoteShellCommand(
        [
          getCurrentCompilerExe(),
          "c",
          "--skipParentCfg",
          "--hints:off",
          "--nimcache:" & base / "cache",
          "-o:" & runner,
          tests / "tester.nim",
        ]
      )
    )
    doAssert code == 0, output

  proc start(args: openArray[string], tmpDir = tmp): Process =
    ## The runner with its input a pipe that stays open, and a short stop (see the header).
    let env = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      env[k] = v
    env["TMPDIR"] = tmpDir
    startProcess(
      runner, args = @args & @["--stop:1"], env = env, options = {poStdErrToStdOut}
    )

  proc run(args: openArray[string], tmpDir = tmp): tuple[output: string, code: int] =
    let p = start(args, tmpDir)
    result.output = p.outputStream.readAll
    result.code = p.waitForExit
    p.close

  proc leftovers(): seq[string] =
    toSeq(walkDir(tmp)).mapIt(it.path)

  proc gone(pid: int): bool =
    ## Waits a little: init reaps what the runner killed.
    for _ in 1 .. 100:
      if kill(pid.Pid, 0) != 0:
        return true
      sleep(50)

  proc waitForFile(path: string) =
    for _ in 1 .. 1200:
      if fileExists(path):
        break
      sleep(50)

  template checkGone(pidArg: int) =
    ## In the calling test: fails it, with the process number, when the process is still alive,
    ## and kills that process.
    let
      pid = pidArg
      ended = gone(pid)
    if not ended:
      checkpoint "process " & $pid & " is still alive"
    check ended
    if not ended:
      discard kill(pid.Pid, SIGKILL)

  suite "test runner":
    test "successful, failed, crashed, hung and rejected files in one run":
      const limit = 6
      var args = @[
        "tinput",
        "tfail",
        "tcrash",
        "tsleep",
        "tbroken",
        "tcleanup",
        "tignore",
        "rcompiles",
        "rother",
        "talone1",
        "talone2",
        "--jobs:4",
        "--timeout:" & $limit,
      ]
      when defined(linux) or defined(macosx):
        args.add "tlibtiff"
      let p = start(args)
      let code = p.waitForExit
      # Check the processes before reading: a process left alive can hold the pipe open.
      check fileExists(pidFile)
      if fileExists(pidFile):
        for pid in readFile(pidFile).splitWhitespace:
          checkGone(pid.parseInt)
      check fileExists(ignorePidFile)
      if fileExists(ignorePidFile):
        checkGone(readFile(ignorePidFile).parseInt)
      let output = p.outputStream.readAll
      p.close
      checkpoint output
      check code == 1
      check "PASS   tinput" in output
      check "PASS   talone1" in output
      check "PASS   talone2" in output
      check "FAIL   tfail (exit 3" in output
      check "this one fails" in output
      check "FAIL   tcrash (signal " & $SIGUSR1 in output
      for name in ["tsleep", "tcleanup", "tignore"]:
        check "FAIL   " & name & " (timed out after " & $limit & "s" in output
      check "could not be stopped" notin output
      check fileExists(cleaned)
      # The default stop limit would let this marker be written.
      check not fileExists(lateFile)
      check "FAIL   tbroken (exit 1" in output
      check "for '\"broken compile fixture\"'" in output
      check "FAIL   rcompiles" in output
      check "expected a failure containing: a warning says this" in output
      check "FAIL   rother" in output
      check "expected a failure containing: a text no compiler says" in output
      when defined(linux) or defined(macosx):
        check "FAIL   tlibtiff" in output
        check "shared library loaded: " in output
        check libName in output
        check "3 of 12 passed, 9 FAILED" in output
      else:
        check "3 of 11 passed, 8 FAILED" in output
      check leftovers().len == 0

    when defined(macosx):
      test "the executable heading is ignored and Linux-only guards are reported":
        source "tformat", "doAssert false, \"the format guard ran on macOS\""
        source "tcanonical",
          """
import std/os
doAssert normalizedPath(getTempDir()) == expandFilename(getTempDir())
"""
        let alias = base / "tmp alias"
        createSymlink(tmp, alias)
        let (output, code) = run(["tinput", "tcanonical", "tformat"], tmpDir = alias)
        checkpoint output
        check code == 0
        check "PASS   tinput" in output
        check "PASS   tcanonical" in output
        check "SKIP   tformat (project files are checked on Linux)" in output

    test "a wrong name":
      let (output, code) = run(["tinput", "tnothing"])
      check code == 2
      check "no test named tnothing" in output

    test "a TMPDIR that cannot hold a folder":
      let (output, code) = run(["tinput"], tmpDir = "/dev/null/x")
      check code == 2
      check "cannot make the temporary folder" in output
      check "Error:" notin output

    for (sig, exitCode) in [(SIGTERM, 143), (SIGINT, 130), (SIGHUP, 129)]:
      test "signal " & $sig & ": stops the running group and cleans up":
        removeFile(pidFile)
        # With one job, tinput ends before tsleep starts. One signal case also checks
        # that the runner reports that result while tsleep is still running.
        let args =
          if sig == SIGTERM:
            @["tinput", "tsleep"]
          else:
            @["tsleep"]
        let p = start(args & @["--jobs:1", "--timeout:90"])
        waitForFile(pidFile)
        require fileExists(pidFile)
        let pids = readFile(pidFile).splitWhitespace.mapIt(it.parseInt)
        if sig == SIGTERM:
          check p.outputStream.readLine.startsWith("PASS   tinput")
          check kill(pids[0].Pid, 0) == 0
        check kill(p.processID.Pid, sig) == 0
        check p.waitForExit(30_000) == exitCode
        # Before the output is read: a process left alive holds that pipe open.
        for pid in pids:
          checkGone(pid)
        check leftovers().len == 0
        check "passed" notin p.outputStream.readAll
        p.close

    test "cross-compilation runs nothing and ignored SIGHUP stays ignored":
      # The foreign target uses its own cache. Give it a separate temporary folder too.
      let crossTmp = base / "cross-tmp"
      createDir(crossTmp)
      const otherOs = when hostOS == "freebsd": "linux" else: "freebsd"
      let cross = start(["tinput", "--os:" & otherOs], tmpDir = crossTmp)

      removeFile(waitingFile)
      removeFile(goFile)
      signal(SIGHUP, SIG_IGN) # the runner inherits it
      let p = start(["twait", "--timeout:60"])
      signal(SIGHUP, SIG_DFL)
      waitForFile(waitingFile)
      check fileExists(waitingFile)
      check kill(p.processID.Pid, SIGHUP) == 0
      writeFile(goFile, "")
      let output = p.outputStream.readAll
      checkpoint output
      check p.waitForExit == 0
      check "1 of 1 passed, 0 FAILED" in output
      check leftovers().len == 0
      p.close

      let crossOutput = cross.outputStream.readAll
      discard cross.waitForExit
      cross.close
      # Whether the compiler can build for this target does not matter here.
      checkpoint crossOutput
      check "nothing was run" in crossOutput

  removeDir(base)
