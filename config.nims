# Tasks for working on this package: `nim <task>` from its directory.
import std/[os, strutils]

let zigcc =
  if findExe("zigcc").len > 0:
    "zigcc"
  else:
    thisDir() / "tools" / "zigcc"

# Windows x86-64 with zig as the C compiler and linker, as the native build.
let windowsFlags =
  "--os:windows --cpu:amd64 --cc:clang -d:zigcc" & " --clang.exe:" & quoteShell(zigcc) &
  " --clang.linkerexe:" & quoteShell(zigcc) &
  " --passC:\"-target x86_64-windows-gnu\" --passL:\"-target x86_64-windows-gnu\""

task buildNative,
  "Build PROJ for this machine into build/ now (compiling does it by itself)":
  exec "sh src/nimProjStatic/native/build.sh"

task buildNativeWindows, "Cross-build PROJ for Windows x86-64 with zig into build/":
  exec "sh src/nimProjStatic/native/build.sh windows-x86_64"

# --skipParentCfg: this package's builds read no configuration of a project
# it sits inside (deps/ of another one).
const tester = "c --skipParentCfg -r --hints:off -o:tests/bin/tester tests/tester.nim"

task test, "Run the test suite (builds PROJ first when needed)":
  selfExec tester

task testRelease, "Run the test suite in release and danger builds":
  selfExec tester & " -d:release"
  selfExec tester & " -d:danger"

task windowsTests, "Cross-build the tests for Windows into tests/bin/windows (not run)":
  mkDir "tests/bin/windows"
  for f in listFiles("tests"):
    let name = f.lastPathPart
    if name.startsWith("t") and name.endsWith(".nim") and name != "tester.nim":
      selfExec "c --skipParentCfg --hints:off -d:release " & windowsFlags &
        " --path:src --path:tests -o:tests/bin/windows/" & name.changeFileExt("exe") &
        " " & f

task docs, "Generate the HTML documentation into htmldocs/":
  # The public modules only: --project would publish private/ too.
  for m in [
    "src/nimProjStatic.nim", "src/nimProjStatic/context.nim",
    "src/nimProjStatic/crs.nim", "src/nimProjStatic/catalog.nim",
    "src/nimProjStatic/transform.nim", "src/nimProjStatic/errors.nim",
    "src/nimProjStatic/identify.nim", "src/nimProjStatic/factors.nim",
  ]:
    selfExec "doc --skipParentCfg --path:src --index:on --outdir:htmldocs " & m
  selfExec "buildIndex -o:htmldocs/theindex.html htmldocs"

task apidoc, "Write docs/api.md from the doc comments":
  selfExec "r --skipParentCfg --path:src tools/apidoc.nim"

task fmt, "Format the Nim sources with nph 0.7.0":
  exec "nph config.nims nimProjStatic.nimble src tests tools"
