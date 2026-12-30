## Test runner: compiles and runs every `tests/t*.nim` in its own process, several
## at a time, so a crash or leftover state in one file cannot reach another and a
## failure names its file.
##
##   nim c -r tests/tester.nim [names] [options] [compiler flags]
##   nim c -r tests/tester.nim -d:release
##   nim c -r tests/tester.nim tgrids rcopycontext nimcheck
##
## Every test runs in an environment set up to mislead PROJ, so it also checks that no
## file outside the program and its grid directories is read: a decoy directory with a
## garbage proj.db, a proj.ini turning the network and "only best" on, and a grid, is
## PROJ_DATA, PROJ_LIB and the working directory of every test; PROJ_AUX_DB names the
## garbage proj.db (PROJ fails on every context if it reads it); PROJ_NETWORK and
## PROJ_ONLY_BEST_DEFAULT are on. Each test program is checked with `ldd` on Linux,
## `otool -L` on macOS or MinGW's `objdump -p` on Windows for imports of PROJ, SQLite
## or libtiff shared libraries.
## Each `tests/reject/r*.nim` must fail to compile with the text on its `## Expect: `
## line. `nimcheck` is `nim check` on a module that imports the package (what editors
## run): it must succeed, whether or not the native build is there.
##
## Options (any other argument that starts with `-` goes to the compiler, for every file):
##   --jobs:N          parallel files (default: half the cores, fewer when /proc/meminfo
##                     shows too little memory for so many)
##   --timeout:S       seconds before a file counts as hung (default 900, as tbuildscript took
##                     more than 200 on a busy computer; 0: never)
##   --stop:S          seconds between SIGTERM and SIGKILL when a file is stopped (default 5).
##                     A test that starts a runner of its own gives that one fewer, or the
##                     inner runner is killed before it has stopped its files
##   --flags:'...'     more compiler flags in one argument (never -r); split like a
##                     command line, so a quoted value keeps its spaces:
##                     --flags:'--path:"dir with space"'
##   --no-timing       leave out files marked `## Runs alone` (timing-sensitive)
##   --only-timing     run only those
##   --compile-only    compile every file, run none (a changed signature must not leave a
##                     test that no longer builds)
##
## With `--os:` of another system the `t*.nim` programs alone are built, none is run, into
## `tests/bin/<system>`, for running there without this runner.
##
## A file's first comment lines can say:
##   ## Runs alone: <why>        measures time: run after the others, one at a time
##   ## Not on Windows: <why>    POSIX-only (sockets, signals, modes): skipped on Windows
## A file is reported as timed out only when the tester killed it: a file that exits 124
## itself is reported as "exit 124". A file's standard input is at its end from the start.
## Each file's line is printed when the file ends, with the end of its output when it
## failed; "N of M passed, K FAILED" comes last. The exit code is 1 on any failure and 2
## when a name or the arguments match no test (a run that tested nothing is a failure), or
## when no temporary folder can be made. SIGINT, SIGTERM and SIGHUP stop every file (SIGTERM
## to its processes, SIGKILL to what is left after --stop seconds), remove the temporary
## folders and exit with 130, 143 or 129. A SIGHUP that was ignored when the tester started
## (`nohup`) stays ignored.
## Every compile and every run of a file gets its own empty temporary directory (TMPDIR,
## TMP, TEMP, so getTempDir() returns it), removed when the tester ends: two files, or two
## testers at once, never share temporary files. Programs, logs and compiler caches are in
## `tests/bin/cache`, apart for debug, release and danger: two testers at once must not
## build the same file in the same mode.
## Where /proc/meminfo is, less than 6 GB available starts files one at a time, whatever
## --jobs says; above that, no more run at once than the memory left has room for. Elsewhere
## the number is half the cores, and free memory does not hold a file back.

import std/[algorithm, os, osproc, sequtils, streams, strtabs, strutils, times]
when not defined(windows):
  import std/posix

const
  project = "nimProjStatic" ## names the temporary folders
  reserveMb = 6 * 1024 ## memory left to the rest of the computer
  testMemoryMb = 400
    ## what one file may need: the most measured was 325 MB (tsqliteexternal)
  fileCompilers = 2
    ## C compilers at a time for each of several files. Nim's own default is one for every
    ## core: 32 zig processes took 2 GB for one file.

type
  Kind = enum
    runs ## compiled, checked for unwanted libraries and run
    refused ## must not compile, and say why
    checked ## `nim check` must pass

  Test = object
    kind: Kind
    name, file, log: string
    alone, notWindows: bool
    expect: string ## of a refused file: what the compiler must say

  Running = object
    idx: int
    p: Process
    started: float

  Outcome = object
    code: int ## the exit code (124 for a hung file, as timeout(1) says)
    hung: bool
      ## killed by --timeout: kept apart from the code, which a file can also exit with

proc header(f: string): Test =
  ## What the first comment lines of f say.
  for line in lines(f):
    if not line.startsWith("##"):
      break
    let l = line.toLowerAscii
    if l.startsWith("## runs alone"):
      result.alone = true
    if l.startsWith("## not on windows"):
      result.notWindows = true
    if line.startsWith("## Expect: "):
      result.expect = line["## Expect: ".len .. ^1].strip

proc splitFlags(s: string): seq[string] =
  ## --flags split like a command line: whitespace separates words except inside '...' or
  ## "..." (anywhere in a word: --path:"a b" is one word), and the quotes are dropped.
  ## Backslashes are kept as they are, so Windows paths pass unchanged.
  var word = ""
  var inWord = false
  var quote = '\0'
  for ch in s:
    if quote != '\0':
      if ch == quote:
        quote = '\0'
      else:
        word.add ch
    elif ch in {'\'', '"'}:
      quote = ch
      inWord = true
    elif ch in Whitespace:
      if inWord:
        result.add word
      word = ""
      inWord = false
    else:
      word.add ch
      inWord = true
  if inWord:
    result.add word

proc wholeNumber(key, val: string): int =
  ## An option's value as a whole number of 0 or more, else the argument error (exit 2).
  try:
    result = parseInt(val)
  except ValueError:
    quit "tester: --" & key & " needs a whole number, not '" & val & "'", 2
  if result < 0:
    quit "tester: --" & key & " needs 0 or more, not " & val, 2

proc targetOs(flags: seq[string]): string =
  ## The system the compiler flags build for.
  result = hostOS
  for f in flags:
    if f.startsWith("--os:") or f.startsWith("--os="):
      result = f["--os:".len .. ^1].toLowerAscii

proc buildMode(flags: seq[string]): string =
  ## debug, release or danger: each has compiler caches and programs of its own.
  result = "debug"
  for f in flags:
    for mode in ["release", "danger"]:
      if f in ["-d:" & mode, "-d=" & mode, "--define:" & mode, "--define=" & mode]:
        result = mode

proc spareMemoryMb(): int =
  ## The memory available above the reserve; negative when there is less. high(int) where
  ## /proc/meminfo is not there, and then the job count is half the cores.
  result = high(int)
  try:
    for line in lines("/proc/meminfo"):
      if line.startsWith("MemAvailable:"):
        return parseInt(line.splitWhitespace[1]) div 1024 - reserveMb
  except IOError, ValueError:
    discard

proc unwantedLibraries(exe: string): string =
  ## The PROJ, SQLite and libtiff shared libraries that exe would load, or the
  ## inspection command's error.
  when defined(linux) or defined(macosx) or defined(windows):
    const
      tool =
        when defined(windows):
          "objdump"
        elif defined(macosx):
          "otool"
        else:
          "ldd"
      command =
        when defined(windows):
          tool & " -p "
        elif defined(macosx):
          tool & " -L "
        else:
          tool & " "
    let (libs, code) = execCmdEx(command & quoteShell(exe))
    if code != 0:
      result = tool & " failed (exit " & $code & "):\n" & libs
    else:
      var heading = defined(macosx) # otool prints the program's own path first.
      for line in libs.splitLines:
        if heading:
          heading = false
        else:
          let entry = line.strip
          # PE headers also print the executable's path and imported function names.
          if not defined(windows) or entry.startsWith("DLL Name: "):
            let name = entry.toLowerAscii
            if "proj" in name or "sqlite" in name or "tiff" in name:
              result.add "shared library loaded: " & entry & "\n"

proc makeDecoy(dir: string) =
  ## The installation PROJ must ignore, in dir, and the environment that names it.
  createDir(dir)
  writeFile(dir / "proj.db", "not a database")
  copyFile(
    currentSourcePath().parentDir / "data" / "grids" / "us_noaa_conus.tif",
    dir / "us_noaa_conus.tif",
  )
  writeFile(
    dir / "proj.ini",
    "[general]\nnetwork = on\nonly_best_default = on\ntmerc_default_algo = evenden_snyder\n",
  )
  putEnv("PROJ_DATA", dir)
  putEnv("PROJ_LIB", dir)
  putEnv("PROJ_NETWORK", "ON")
  putEnv("PROJ_ONLY_BEST_DEFAULT", "YES")
  putEnv("PROJ_AUX_DB", dir / "proj.db")

proc execMode() =
  ## tester --exec <log> <exe> [args]: run exe, its output (stdout and stderr) to log, and exit
  ## with its exit code. On POSIX it first leads a new process group, so that the tester can
  ## kill the whole tree (the test and what it started).
  when not defined(windows):
    discard setsid()
  let log = paramStr(2)
  var args: seq[string]
  for i in 4 .. paramCount():
    args.add paramStr(i)
  let f = open(log, fmWrite)
  let p = startProcess(paramStr(3), args = args, options = {poStdErrToStdOut})
  p.inputStream.close # nothing is coming: a file that reads its input sees the end
  # Written as it arrives (read() returns what is there), so a test killed for hanging still
  # leaves what it printed before it hung.
  var buf = newString(4096)
  while true:
    let n =
      when defined(windows):
        p.outputStream.readData(buf[0].addr, buf.len)
      else:
        posix.read(p.outputHandle.cint, buf[0].addr, buf.len)
    if n <= 0:
      break
    f.write buf[0 ..< n]
    f.flushFile
  let code = p.waitForExit
  p.close
  f.close
  when defined(windows):
    quit code
  else:
    exitnow(code.cint) # quit() would turn 128 + signal into 127

when not defined(windows):
  var stopSignal {.volatile.}: cint ## the SIGINT, SIGTERM or SIGHUP received, else 0

proc stopped(): bool =
  ## Whether SIGINT, SIGTERM or SIGHUP was received.
  when not defined(windows):
    result = stopSignal != 0

proc quitStopped() =
  ## Says so and exits with 128 + the signal.
  when not defined(windows):
    echo "tester: interrupted"
    stdout.flushFile
    exitnow(128 + stopSignal) # quit() would turn it into 127

when defined(windows):
  proc killTree(p: Process): bool =
    ## Kills p and everything it started; true when p is gone. Never waits without a limit: a
    ## process that cannot be stopped is left behind (and reported), not waited for.
    # taskkill as a program, not through a shell: its arguments only.
    var ok = false
    try:
      let tk = startProcess(
        "taskkill",
        args = ["/T", "/F", "/PID", $p.processID],
        options = {poUsePath, poStdErrToStdOut},
      )
      ok = tk.waitForExit(10_000) == 0
      tk.close
    except OSError:
      discard
    if not ok:
      p.kill # the --exec wrapper at least
    discard p.waitForExit(10_000)
    not p.running

else:
  proc groupLeft(p: Process): bool =
    ## Whether p, or anything in the process group it leads, is still there. The group
    ## outlives its leader while a member runs, so a reaped leader does not end it.
    p.running or posix.kill(-p.processID.Pid, 0) == 0

proc killTrees(ps: seq[Process], stop: int): seq[bool] =
  ## Stops each process and everything it started, on POSIX with `stop` seconds between
  ## SIGTERM and SIGKILL; result[i] is true when ps[i] is gone.
  ## Never waits without a limit: a process that cannot be stopped is left behind (and
  ## reported), not waited for.
  when defined(windows):
    for p in ps:
      result.add p.killTree
  else:
    # SIGTERM to every group at once, so that a runner inside one cleans up; SIGKILL to what
    # is still there after `stop` seconds. Then a second short wait for the reaping.
    for p in ps:
      discard posix.kill(-p.processID.Pid, SIGTERM)
    let deadline = epochTime() + stop.float
    # A group seen gone is not asked for again: its number may be another's by then.
    var left = ps.filterIt(it.groupLeft)
    while left.len > 0 and epochTime() < deadline:
      sleep(50)
      left = left.filterIt(it.groupLeft)
    for p in left:
      discard posix.kill(-p.processID.Pid, SIGKILL)
    let reapedBy = epochTime() + 1.0
    while epochTime() < reapedBy and ps.anyIt(it.running):
      sleep(50)
    result = ps.mapIt(not it.running)

proc main() =
  if paramCount() >= 3 and paramStr(1) == "--exec":
    execMode()
  when not defined(windows):
    onSignal(SIGINT, SIGTERM):
      stopSignal = sig
    # Asked without setting a handler. signal() returns nothing in Nim 2.2, and
    # std/posix's sigaction() cannot be given no new action.
    proc query(
      sig: cint, act: ptr Sigaction, old: var Sigaction
    ): cint {.importc: "sigaction", header: "<signal.h>".}

    var hup: Sigaction
    discard query(SIGHUP, nil, hup) # cannot fail for SIGHUP
    if hup.sa_handler != SIG_IGN: # else nohup's setting, which stays
      onSignal(SIGHUP):
        stopSignal = sig
  var
    jobs = max(1, min(countProcessors() div 2, spareMemoryMb() div testMemoryMb))
    flags: seq[string]
    timeout = 900
    stop = 5
    noTiming, onlyTiming, compileOnly = false
    names: seq[string]
  for arg in commandLineParams():
    let
      parts = arg.split({':', '='}, maxsplit = 1)
      val =
        if parts.len > 1:
          parts[1]
        else:
          ""
    if not arg.startsWith("-"):
      names.add arg.extractFilename.changeFileExt("")
    else:
      case parts[0]
      of "--jobs", "-j":
        jobs = max(1, wholeNumber("jobs", val))
      of "--flags":
        flags.add val.splitFlags
      of "--timeout":
        timeout = wholeNumber("timeout", val)
      of "--stop":
        stop = wholeNumber("stop", val)
      of "--no-timing":
        noTiming = true
      of "--only-timing":
        onlyTiming = true
      of "--compile-only":
        compileOnly = true
      else:
        flags.add arg

  # The tester runs the tests itself (under its timeout, never during --compile-only).
  for f in flags:
    if f in ["-r", "--run", "--r"] or f.startsWith("--run:") or f.startsWith("-r:"):
      quit "tester: leave out " & f & ": the tester runs the tests itself", 2

  let
    dir = currentSourcePath().parentDir
    src = dir.parentDir / "src"
    target = targetOs(flags)
    cross = target != hostOS
    cache = dir / "bin" / "cache" / (if cross: target else: buildMode(flags))
    decoy = cache / "decoy-proj-data"
    nim = getCurrentCompilerExe()
    # On Linux by its process: another `nim test` may build this program's file again.
    self =
      when defined(linux):
        "/proc/" & $getCurrentProcessId() & "/exe"
      else:
        getAppFilename()
  # Every temporary folder of this run is in this one.
  var tmpRoot = getTempDir() / project & "-" & $getCurrentProcessId()
  compileOnly = compileOnly or cross # programs for another system cannot run here
  makeDecoy(decoy)
  var tests: seq[Test]
  var known: seq[string]

  proc consider(kind: Kind, name, file: string) =
    ## Adds the test unless the names or the filters leave it out.
    known.add name
    var t = header(file)
    let skipped =
      (names.len > 0 and name notin names) or (defined(windows) and t.notWindows) or
      (noTiming and t.alone) or (onlyTiming and not t.alone)
    if not skipped:
      when defined(macosx):
        let reason =
          case name
          of "tapidoc", "tpages", "tcontainer", "tformat":
            "project files are checked on Linux"
          of "tpack":
            "the packer test uses GNU tar"
          of "tbuildscript":
            "the build-script test uses timeout, /proc and sha256sum"
          else:
            ""
        if reason.len > 0:
          echo "SKIP   ", name, " (", reason, ")"
          return
      t.kind = kind
      t.name = name
      t.file = file
      t.log = cache / name & ".log"
      tests.add t

  for f in walkFiles(dir / "t*.nim"):
    let n = f.extractFilename.changeFileExt("")
    if n != "tester":
      consider(runs, n, f)
  if not cross:
    for f in walkFiles(dir / "reject" / "r*.nim"):
      consider(refused, f.extractFilename.changeFileExt(""), f)
    consider(checked, "nimcheck", dir / "tcrs.nim")
  tests.sort(
    proc(a, b: Test): int =
      cmp(a.name, b.name)
  )
  for n in names:
    if n notin known:
      quit "tester: no test named " & n, 2
  if tests.len == 0:
    quit "tester: no tests to run (check the names and filters)", 2

  try:
    removeDir(tmpRoot)
    createDir(tmpRoot)
    when defined(macosx):
      # TMPDIR may use /var/folders, while getCurrentDir returns /private/var/folders.
      tmpRoot = expandFilename(tmpRoot)
  except OSError as e:
    quit "tester: cannot make the temporary folder " & tmpRoot & ": " & e.msg, 2
  var tmpCount = 0

  proc removeTmp() =
    try:
      removeDir(tmpRoot)
    except OSError as e: # such as a read-only folder that a killed test left
      echo "tester: ", tmpRoot, " is left behind: ", e.msg

  proc wrapped(
      log, exe: string, args: seq[string], tmp: string, workDir = ""
  ): Process =
    # This program again, in --exec mode: it runs exe and saves its output to log, so this
    # loop holds no pipes and never blocks on a test's output.
    let env = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      env[k] = v
    for k in ["TMPDIR", "TMP", "TEMP"]:
      env[k] = tmp
    startProcess(
      self,
      workingDir = workDir,
      args = @["--exec", log, exe] & args,
      env = env,
      options = {poParentStreams},
    )

  proc binary(t: Test): string =
    if cross:
      dir / "bin" / target / t.name & (if target == "windows": ".exe" else: "")
    else:
      cache / t.name / t.name.addFileExt(ExeExt)

  proc compileLog(t: Test): string =
    cache / t.name & ".compile.log"

  proc freshTmp(t: Test): string =
    result = tmpRoot / t.name & "-" & $tmpCount
    inc tmpCount
    createDir(result)

  proc compile(t: Test): Process =
    var args = @[
      if t.kind == checked: "check" else: "c",
      "--skipParentCfg",
      "--hints:off",
      "--nimcache:" & cache / t.name,
      "--path:" & src,
    ]
    if min(jobs, tests.len) > 1:
      args.add "--parallelBuild:" & $fileCompilers
    if t.kind != checked:
      args.add ["--path:" & dir, "-o:" & t.binary]
      if not cross:
        args.add "-d:nimProjStaticRunner"
      args.add flags
    args.add "-d:nimProjStaticFromSource"
    args.add t.file
    wrapped(t.compileLog, nim, args, freshTmp(t))

  proc run(t: Test): Process =
    # In the decoy directory: PROJ must not look in the working directory.
    wrapped(t.log, t.binary, @[], freshTmp(t), decoy)

  # Runs `step` for each index, `parallel` at a time, `limit` seconds each (0: none), and
  # calls `done` for each as it ends.
  proc runAll(
      idxs: seq[int],
      parallel: int,
      step: proc(t: Test): Process,
      limit: int,
      done: proc(i: int, o: Outcome),
  ) =
    var queue = idxs
    var running: seq[Running]
    var fill = true # at the beginning, and again when a file has ended
    try:
      while (queue.len > 0 or running.len > 0) and not stopped():
        if fill:
          # Short of memory: one at a time, so that several testers at once cannot fill the
          # machine.
          var room = spareMemoryMb() div testMemoryMb
          while queue.len > 0 and running.len < parallel and
              (running.len == 0 or room > 0):
            let i = queue[0]
            queue.delete(0)
            running.add Running(idx: i, p: step(tests[i]), started: epochTime())
            dec room
        fill = false
        var k = 0
        while k < running.len:
          let r = running[k]
          var o = Outcome()
          var ended = true
          if not r.p.running:
            o = Outcome(code: r.p.peekExitCode)
          elif limit > 0 and epochTime() - r.started > limit.float:
            let gone = killTrees(@[r.p], stop)[0]
            let f = open(tests[r.idx].log, fmAppend)
            f.write "\n(timed out after " & $limit & "s" & (
              if gone: ")\n"
              else: "; it could not be stopped: pid " & $r.p.processID & " left)\n"
            )
            f.close
            o = Outcome(code: 124, hung: true)
          else:
            ended = false
          if ended:
            r.p.close
            running.delete(k)
            done(r.idx, o)
            fill = true
          else:
            inc k
        sleep(50)
    finally: # a signal, or an error of the tester's own: nothing is left running
      discard killTrees(running.mapIt(it.p), stop)
    if stopped():
      removeTmp()
      quitStopped()

  proc judge(t: Test, compiled: Outcome): Outcome =
    ## What the end of its compile says about t; a failure's log says why.
    let output = readFile(t.compileLog)
    result = compiled
    var problem = ""
    case t.kind
    of refused:
      if compiled.code == 0 or t.expect.len == 0 or t.expect notin output:
        problem = "expected a failure containing: " & t.expect
      else:
        result = Outcome(code: 0)
    of runs:
      if compiled.code == 0 and not cross:
        problem = unwantedLibraries(t.binary)
    of checked:
      discard
    if problem.len > 0:
      result = Outcome(code: 1)
    writeFile(t.log, output & problem)

  var failures = 0

  proc why(o: Outcome): string =
    if o.hung:
      "timed out after " & $timeout & "s"
    elif not defined(windows) and o.code > 128:
      "signal " & $(o.code - 128)
    else:
      "exit " & $o.code

  proc report(i: int, o: Outcome) =
    let t = tests[i]
    if o.code == 0 and not o.hung:
      echo (if compileOnly: "BUILT  " else: "PASS   "), t.name
      when defined(macosx) or defined(windows):
        if not compileOnly and t.kind == runs:
          for line in lines(t.log):
            if line.startsWith("skipped: "):
              echo "       ", line
    else:
      inc failures
      echo "FAIL   ", t.name, " (", why(o), ", log ", t.log, ")"
      # Without the cases that passed, or the failed ones could be far above the end.
      let lines = readFile(t.log).strip.splitLines.filterIt("[OK]" notin it)
      for l in lines[max(0, lines.len - 40) .. ^1]:
        echo "       ", l

  # Compile everything first (the timeout is for running, not compiling); a file that does
  # not compile fails with the compiler's output as its log.
  var normal, alone: seq[int]
  proc compiled(i: int, o: Outcome) =
    let verdict = judge(tests[i], o)
    if verdict.code != 0 or tests[i].kind != runs or compileOnly:
      report(i, verdict)
    elif tests[i].alone:
      alone.add i
    else:
      normal.add i

  let t0 = epochTime()
  runAll(toSeq(0 ..< tests.len), jobs, compile, 0, compiled)
  runAll(normal, jobs, run, timeout, report)
  runAll(alone, 1, run, timeout, report)
  removeTmp()
  if stopped():
    quitStopped()

  let seconds = formatFloat(epochTime() - t0, ffDecimal, 1)
  if compileOnly:
    echo tests.len - failures,
      " of ",
      tests.len,
      " compiled, ",
      failures,
      " FAILED (",
      seconds,
      "s; nothing was run)"
  else:
    echo tests.len - failures,
      " of ", tests.len, " passed, ", failures, " FAILED (", seconds, "s)"
  quit(if failures > 0: 1 else: 0)

main()
