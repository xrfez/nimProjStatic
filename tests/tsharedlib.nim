## A shared library (`--app:lib`) that makes a context, a CRS and a transformer at
## module level: Nim runs that code while the library is loaded, and PROJ's own
## constructors must have run before it. A child process loads the library with
## core dumps disabled on macOS and a core limit of 1 on Linux.
## Seen to crash on a Mac (exit 139) without the `{.link.}` and `-u` lines in
## private/abi.nim. Also seen to fail (signal 11 in the child) without those two
## lines, and without the `-u` line alone.
## The library is built as this test was (`-d:danger`, else `-d:release`, else
## debug).
## Seen to fail on Windows after changing the expected easting in the child, and with
## " -lucrt" alone in private/abi.nim (the library then has two C runtimes).
## There the thread that loaded the library, in which PROJ has thrown and caught, ends
## after the library is unloaded. Seen to crash (under wine) without `SlotOwner` in
## native/windows-exception-globals.cpp.

when defined(linux) or defined(macosx) or (defined(windows) and not defined(zigcc)):
  import std/[dynlib, os, osproc, tempfiles]
  when defined(windows) and defined(gcc):
    import crtimports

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

  proc load(path: string): LibHandle =
    ## The child: loads the library at `path` and checks what it computed.
    let lib = loadLib(path)
    doAssert lib != nil, "the library does not load"
    let run = cast[proc(): cdouble {.cdecl, gcsafe.}](lib.symAddr("run"))
    doAssert run != nil
    doAssert abs(run() - 452019.4386) < 0.001
    result = lib

  when defined(windows):
    var
      loaded: Channel[LibHandle]
      unloaded: Channel[bool]

    proc loadAndOutlive(path: string) {.thread.} =
      ## Ends after the main thread has unloaded the library.
      loaded.send(load(path))
      discard unloaded.recv()

  if paramCount() == 1:
    when defined(windows):
      var user: Thread[string]
      loaded.open()
      unloaded.open()
      createThread(user, loadAndOutlive, paramStr(1))
      unloadLib(loaded.recv())
      unloaded.send(true)
      joinThread(user)
    else:
      discard load(paramStr(1))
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
      when defined(windows) and defined(gcc):
        let foreign = foreignCrtImports(lib)
        doAssert foreign.len == 0, "from msvcrt.dll: " & $foreign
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
