## The test runner itself: a copy of tests/tester.nim in a temporary folder runs small files
## written there, none of which imports the package, so this takes seconds.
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
## text; on Linux, a program loading libtiff (a small fake one) not refused.
## Not held by any test: the memory room (the spare memory that holds back files) when
## memory is short, and a full disk.
## The runners started here get `--stop:1`, and no file sleeps longer than its test needs: when
## the runner of this file is stopped, they have stopped their own files before its SIGKILL.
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

  source "tpass", "echo \"fine\"\n"
  source "tcrs", "" # the module the runner's nimcheck entry is about
  source "tfail", "quit \"this one fails\", 3\n"
  source "tcrash",
    """
import std/posix
signal(SIGSEGV, SIG_DFL)
discard kill(getpid(), SIGSEGV)
"""
  source "tbroken", "let x: int = \"no\"\n"
  source "tstdin", "doAssert stdin.readAll == \"\"\n"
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
  when defined(linux): # the runner checks libraries there only
    # A small libtiff.so.9 built here; the program links it, so ldd names it.
    let libDir = base / "lib"
    createDir(libDir)
    writeFile(base / "tiff.c", "int tiffVersion(void) { return 9; }\n")
    block:
      let (output, code) = execCmdEx(
        quoteShellCommand(
          ["cc", "-shared", "-fPIC", "-o", libDir / "libtiff.so.9", base / "tiff.c"]
        )
      )
      doAssert code == 0, output
    source "tlibtiff",
      """
{.passL: "-L$1 -l:libtiff.so.9".}
proc tiffVersion(): cint {.importc.}
echo tiffVersion()
""" %
        [libDir]
  # Its own number, the wrapper's and a child's, written when all of them are there.
  # Its name sorts after tpass: with --jobs:1, tpass has ended when it starts.
  let pidFile = base / "pids"
  source "tsleep",
    """
import std/[os, osproc, posix]
let child = startProcess("/bin/sleep", args = ["30"])
writeFile($1 & ".new", $$getpid() & " " & $$getppid() & " " & $$child.processID)
moveFile($1 & ".new", $1)
sleep(30_000)
""" %
      [pidFile.escape]
  # Each fails when the other is running.
  for name in ["talone1", "talone2"]:
    source name,
      """
## Runs alone: the other one must not run too.
import std/[os, posix]
doAssert mkdir($1, 0o700) == 0, "another file is running"
sleep(1000)
removeDir($1)
""" %
        [(base / "busy").escape]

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

  suite "test runner":
    test "a passing file, one that reads its input, and an empty TMPDIR afterwards":
      let (output, code) = run(["tpass", "tstdin", "--timeout:30"])
      check code == 0
      check "PASS   tpass" in output
      check "PASS   tstdin" in output
      check "2 of 2 passed, 0 FAILED" in output
      check leftovers().len == 0

    test "failing, crashing, hanging and not compiling files":
      removeFile(pidFile)
      let p = start(["tpass", "tfail", "tcrash", "tsleep", "tbroken", "--timeout:10"])
      let code = p.waitForExit
      # Before the output is read: a process left alive holds that pipe open.
      for pid in readFile(pidFile).splitWhitespace:
        check gone(pid.parseInt)
      let output = p.outputStream.readAll
      p.close
      check code == 1
      check "FAIL   tfail (exit 3" in output
      check "this one fails" in output
      check "FAIL   tcrash (signal 11" in output
      check "FAIL   tsleep (timed out after 10s" in output
      check "FAIL   tbroken (exit 1" in output
      check "type mismatch" in output
      check "1 of 5 passed, 4 FAILED" in output
      check leftovers().len == 0

    test "a timed-out file gets SIGTERM first, so that it cleans up":
      removeFile(cleaned)
      let (output, code) = run(["tcleanup", "--timeout:3"])
      check code == 1
      check "FAIL   tcleanup (timed out after 3s" in output
      check "could not be stopped" notin output
      check fileExists(cleaned)
      check leftovers().len == 0

    test "a group that ignores SIGTERM is killed after the limit, nothing left":
      removeFile(ignorePidFile)
      removeFile(lateFile)
      let p = start(["tignore", "--timeout:2"])
      let code = p.waitForExit
      # Before the output is read: a process left alive holds that pipe open.
      check gone(readFile(ignorePidFile).parseInt)
      check not fileExists(lateFile) # --stop:1, not the default
      let output = p.outputStream.readAll
      p.close
      check code == 1
      check "FAIL   tignore (timed out after 2s" in output
      check leftovers().len == 0

    test "a reject file that compiles, and one that fails with another text":
      let (output, code) = run(["rcompiles", "rother"])
      checkpoint output
      check code == 1
      check "FAIL   rcompiles" in output
      check "expected a failure containing: a warning says this" in output
      check "FAIL   rother" in output
      check "expected a failure containing: a text no compiler says" in output
      check "0 of 2 passed, 2 FAILED" in output
      check leftovers().len == 0

    when defined(linux):
      test "a program that loads libtiff":
        let (output, code) = run(["tlibtiff", "--timeout:30"])
        checkpoint output
        check code == 1
        check "FAIL   tlibtiff" in output
        check "shared library loaded: " in output
        check "libtiff.so.9" in output
        check leftovers().len == 0

    test "a wrong name":
      let (output, code) = run(["tpass", "tnothing"])
      check code == 2
      check "no test named tnothing" in output

    test "files that run alone":
      let (output, code) = run(["talone1", "talone2", "--jobs:4", "--timeout:30"])
      checkpoint output
      check code == 0

    test "a TMPDIR that cannot hold a folder":
      let (output, code) = run(["tpass"], tmpDir = "/dev/null/x")
      check code == 2
      check "cannot make the temporary folder" in output
      check "Error:" notin output

    test "another system is compiled for, never run":
      # Whether this machine can compile for it does not matter here.
      let (output, _) = run(["tpass", "--os:freebsd"])
      checkpoint output
      check "nothing was run" in output

    for (sig, exitCode) in [(SIGTERM, 143), (SIGINT, 130), (SIGHUP, 129)]:
      test "signal " & $sig & ": each line as its file ends, then nothing left":
        removeFile(pidFile)
        let p = start(["tpass", "tsleep", "--jobs:1", "--timeout:60"])
        # Read while tsleep hangs.
        check p.outputStream.readLine.startsWith("PASS   tpass")
        for _ in 1 .. 600:
          if not fileExists(pidFile):
            sleep(50)
        require fileExists(pidFile)
        let pids = readFile(pidFile).splitWhitespace.mapIt(it.parseInt)
        check kill(p.processID.Pid, sig) == 0
        check p.waitForExit(30_000) == exitCode
        # Before the output is read: a process left alive holds that pipe open.
        for pid in pids:
          let ended = gone(pid)
          check ended
          if not ended:
            discard kill(pid.Pid, SIGKILL)
        check leftovers().len == 0
        check "passed" notin p.outputStream.readAll
        p.close

    test "a SIGHUP ignored at the start, as under nohup, stays ignored":
      removeFile(waitingFile)
      removeFile(goFile)
      signal(SIGHUP, SIG_IGN) # the runner inherits it
      let p = start(["twait", "--timeout:60"])
      signal(SIGHUP, SIG_DFL)
      for _ in 1 .. 600:
        if not fileExists(waitingFile):
          sleep(50)
      check fileExists(waitingFile)
      check kill(p.processID.Pid, SIGHUP) == 0
      writeFile(goFile, "")
      let output = p.outputStream.readAll
      checkpoint output
      check p.waitForExit == 0
      check "1 of 1 passed, 0 FAILED" in output
      p.close

  removeDir(base)
