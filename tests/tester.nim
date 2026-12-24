## Test runner: compiles every `tests/t*.nim` and runs it, in an environment
## set up to mislead PROJ, so every test also checks that no file outside the
## program and its grid directories is read: a decoy directory with a garbage
## proj.db, a proj.ini turning the network and "only best" on, and a grid, is
## PROJ_DATA, PROJ_LIB and the working directory of every test; PROJ_AUX_DB
## names the garbage proj.db (PROJ fails on every context if it reads it);
## PROJ_NETWORK and PROJ_ONLY_BEST_DEFAULT are on. On Linux each test program
## is checked with `ldd` to load no PROJ, SQLite or libtiff shared library.
## Each `tests/reject/r*.nim` must fail to compile with the text on its
## `## Expect: ` line. `nim check` on a module that imports the package (what
## editors run) must succeed, whether or not the native build is there.
##
##   nim c -r tests/tester.nim [test names] [compiler flags]
##   nim c -r tests/tester.nim -d:release
##   nim c -r tests/tester.nim tgrids

import std/[os, osproc, strutils]

let
  testsDir = currentSourcePath().parentDir
  binDir = testsDir / "bin"
  nim = getCurrentCompilerExe()

var flags, only: seq[string]
for i in 1 .. paramCount():
  let a = paramStr(i)
  if a.startsWith("-"):
    flags.add a
  else:
    only.add a.changeFileExt("")

proc selected(name: string): bool =
  only.len == 0 or name in only

proc compile(src, exe: string, extra: openArray[string] = []): (string, int) =
  var args = @[
    "c",
    "--skipParentCfg",
    "--hints:off",
    "-d:nimProjStaticRunner",
    "--path:" & testsDir.parentDir / "src",
    "--path:" & testsDir,
    "-o:" & exe,
  ]
  args.add flags
  args.add extra
  args.add src
  execCmdEx(quoteShellCommand(@[nim] & args))

# The decoy installation PROJ must ignore.
let decoy = binDir / "decoy-proj-data"
createDir(decoy)
writeFile(decoy / "proj.db", "not a database")
copyFile(testsDir / "data" / "grids" / "us_noaa_conus.tif", decoy / "us_noaa_conus.tif")
writeFile(
  decoy / "proj.ini",
  "[general]\nnetwork = on\nonly_best_default = on\ntmerc_default_algo = evenden_snyder\n",
)
putEnv("PROJ_DATA", decoy)
putEnv("PROJ_LIB", decoy)
putEnv("PROJ_NETWORK", "ON")
putEnv("PROJ_ONLY_BEST_DEFAULT", "YES")
putEnv("PROJ_AUX_DB", decoy / "proj.db")

proc run(exe: string): int =
  # In the decoy directory: PROJ must not look in the working directory.
  let p = startProcess(exe, workingDir = decoy, options = {poParentStreams})
  result = p.waitForExit()
  p.close()

var failed: seq[string]
var ran = 0

for f in walkFiles(testsDir / "t*.nim"):
  let name = f.splitFile.name
  if name != "tester" and selected(name):
    inc ran
    let exe = binDir / name.addFileExt(ExeExt)
    echo "== ", name
    let (output, code) = compile(f, exe)
    if code != 0:
      echo output
      failed.add name & " (compile)"
    else:
      when defined(linux):
        let (libs, _) = execCmdEx("ldd " & quoteShell(exe))
        for line in libs.splitLines:
          let l = line.toLowerAscii
          if "proj" in l or "sqlite" in l or "tiff" in l:
            echo "shared library loaded: ", line.strip
            failed.add name & " (ldd)"
      if run(exe) != 0:
        failed.add name

for f in walkFiles(testsDir / "reject" / "r*.nim"):
  let name = f.splitFile.name
  if selected(name):
    inc ran
    echo "== ", name, " (must not compile)"
    var expect = ""
    for line in lines(f):
      if line.startsWith("## Expect: "):
        expect = line["## Expect: ".len .. ^1].strip
    let (output, code) = compile(f, binDir / name.addFileExt(ExeExt))
    if code == 0 or expect.len == 0 or expect notin output:
      echo output
      echo "expected a failure containing: ", expect
      failed.add name
    else:
      echo "  refused: ", expect

if selected("nimcheck"):
  inc ran
  echo "== nimcheck (nim check must pass)"
  let (output, code) = execCmdEx(
    quoteShellCommand(
      @[
        nim,
        "check",
        "--skipParentCfg",
        "--hints:off",
        "--path:" & testsDir.parentDir / "src",
        testsDir / "tcrs.nim",
      ]
    )
  )
  if code != 0:
    echo output
    failed.add "nimcheck"

if ran == 0:
  quit "no test matched " & only.join(" ")
if failed.len > 0:
  quit "FAILED: " & failed.join(", ")
echo "all ", ran, " passed"
