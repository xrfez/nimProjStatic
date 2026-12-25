## The test runner itself: a copy of tests/tester.nim in a temporary folder runs small files
## written there, none of which imports the package, so this takes seconds.
##
## Seen to fail with each of these changed in tester.nim alone: a failure counted as a pass;
## the hung file not killed; the compile result not judged; an unknown name accepted; the
## lines printed after the last file; no handler for SIGINT and SIGTERM; the running groups
## not killed; a file's process group not killed; the temporary folder kept; the wrapper's
## input left open; `quit` for either `exitnow`; `Runs alone` files run with the others;
## `--os:` of another system not implying --compile-only; the OSError of the temporary
## folder not caught.
## Not on Windows: signals, and process numbers.

when not defined(windows):
  import std/[os, osproc, sequtils, streams, strtabs, strutils, unittest]
  import std/posix except Time

  let
    base = getTempDir() / "trunner-" & $getCurrentProcessId()
    tests = base / "tests"
    tmp = base / "tmp" ## the TMPDIR of the runner under test
    runner = base / "tester"
  removeDir(base)
  createDir(tests / "data" / "grids")
  createDir(base / "src")
  createDir(tmp)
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
  # Its own number, the wrapper's and a child's, written when all of them are there.
  let pidFile = base / "pids"
  source "thang",
    """
import std/[os, osproc, posix]
let child = startProcess("/bin/sleep", args = ["120"])
writeFile($1 & ".new", $$getpid() & " " & $$getppid() & " " & $$child.processID)
moveFile($1 & ".new", $1)
sleep(120_000)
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
    ## The runner with its input a pipe that stays open.
    let env = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      env[k] = v
    env["TMPDIR"] = tmpDir
    startProcess(runner, args = args, env = env, options = {poStdErrToStdOut})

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
      let p = start(["tpass", "tfail", "tcrash", "thang", "tbroken", "--timeout:10"])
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
      check "FAIL   thang (timed out after 10s" in output
      check "FAIL   tbroken (exit 1" in output
      check "type mismatch" in output
      check "1 of 5 passed, 4 FAILED" in output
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
      let (output, _) = run(["tpass", "--os:macosx"])
      checkpoint output
      check "nothing was run" in output

    for (sig, exitCode) in [(SIGTERM, 143), (SIGINT, 130)]:
      test "signal " & $sig & ": each line as its file ends, then nothing left":
        removeFile(pidFile)
        let p = start(["tpass", "thang", "--jobs:2", "--timeout:60"])
        # Read while thang hangs.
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

  removeDir(base)
