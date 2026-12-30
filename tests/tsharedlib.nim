## A shared library (`--app:lib`) that makes a context, a CRS and a transformer at
## module level: Nim runs that code while the library is loaded, and PROJ's own
## constructors must have run before it. A child process loads the library with
## core dumps disabled on macOS and a core limit of 1 on Linux.
## Seen to crash on a Mac (exit 139) without the `{.link.}` and `-u` lines in
## private/abi.nim. Also seen to fail (signal 11 in the child) without those two
## lines, and without the `-u` line alone.
## The library is built as this test was (`-d:danger`, else `-d:release`, else
## debug).
## Seen to fail on Windows after changing the expected easting in the child.

when defined(linux) or defined(macosx) or (defined(windows) and not defined(zigcc)):
  import std/[dynlib, os, osproc, tempfiles]

  const
    nimProjStaticDir {.strdefine.} = "" # as this test was compiled
    libName =
      when defined(windows):
        "early.dll"
      elif defined(macosx):
        "libearly.dylib"
      else:
        "libearly.so"
    program = """
import nimProjStatic
let ctx = newProjContext()
let crs = ctx.newCrs("EPSG:32614")
let matches = crs.getEpsgMatches().len
let t = ctx.newTransformer("EPSG:4326", "EPSG:32614")
let x = t.transform(Coord(x: -99.5, y: 30.5)).x
proc run(): cdouble {.exportc, dynlib.} =
  if matches > 0: x else: 0
"""

  proc load(path: string) =
    ## The child: loads the library at `path` and checks what it computed.
    let lib = loadLib(path)
    doAssert lib != nil, "the library does not load"
    let run = cast[proc(): cdouble {.cdecl.}](lib.symAddr("run"))
    doAssert run != nil
    doAssert abs(run() - 452019.4386) < 0.001

  if paramCount() == 1:
    load(paramStr(1))
  else:
    let dir = createTempDir("nimProjStaticLib-", "")
    try:
      let lib = dir / libName
      writeFile(dir / "early.nim", program)
      var args = @[
        getCurrentCompilerExe(),
        "c",
        "--app:lib",
        "--skipParentCfg",
        "--hints:off",
        "-d:nimProjStaticNoAutoBuild",
        "--nimcache:" & dir / "cache",
        "--path:" & currentSourcePath().parentDir.parentDir / "src",
        "-o:" & lib,
      ]
      when defined(danger):
        args.add "-d:danger"
      elif defined(release):
        args.add "-d:release"
      if nimProjStaticDir.len > 0:
        args.add "-d:nimProjStaticDir=" & nimProjStaticDir
      args.add dir / "early.nim"
      let (built, buildCode) = execCmdEx(quoteShellCommand(args))
      doAssert buildCode == 0, built
      let child =
        when defined(windows):
          [getAppFilename(), lib]
        elif defined(macosx):
          ["sh", "-c", "ulimit -c 0 && exec \"$@\"", "sh", getAppFilename(), lib]
        else:
          ["prlimit", "--core=1", "--", getAppFilename(), lib]
      let (output, code) = execCmdEx(quoteShellCommand(child))
      doAssert code == 0, "loading the library: exit " & $code & "\n" & output
    finally:
      removeDir(dir)
else:
  echo "skipped: the shared-library test requires a native compiler"
