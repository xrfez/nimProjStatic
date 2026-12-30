## A program that compiles SQLite itself and links with
## -d:nimProjStaticExternalSqlite: no duplicate symbols, PROJ runs on the
## program's SQLite, and `sqliteProblem` says whether that SQLite suits PROJ.
## `newProjContext` raises `ProjError` with that reason when it does not.
## The amalgamation is copied from the native build's source folder, which
## build.sh leaves beside the build (build/src). On Windows the test uses the folder named by
## `-d:nimProjStaticDir`; on Linux and macOS it asks the script (`--where`).
## The program compiled here may not start a native build.
## Seen to fail on Windows with the build folder omitted from the nested compile, and with
## " -lucrt" alone in private/abi.nim (the program then has two C runtimes).

when defined(linux) or defined(macosx) or (defined(windows) and not defined(zigcc)):
  import std/[os, osproc, strutils, tempfiles]
  when defined(windows) and defined(gcc):
    import crtimports

  const nimProjStaticDir {.strdefine.} = "" # as this test was compiled

  let
    testsDir = currentSourcePath().parentDir
    root = testsDir.parentDir

  proc findAmalgamation(): string =
    var buildDir = nimProjStaticDir
    when not defined(windows):
      const
        system = when defined(macosx): "macos" else: "linux"
        cpu = when defined(arm64): "aarch64" else: "x86_64"
        target = system & "-" & cpu
      let
        script = root / "src" / "nimProjStatic" / "native" / "build.sh"
        (where, code) = execCmdEx(
          "sh " & quoteShell(script) & " --where " & target &
            (if nimProjStaticDir.len > 0: " " & quoteShell(nimProjStaticDir)
            else: "")
        )
      doAssert code == 0, where
      for line in where.splitLines:
        if line.startsWith("nimProjStatic-dir: "):
          buildDir = line["nimProjStatic-dir: ".len .. ^1].strip
    if buildDir.len > 0:
      for d in walkDirs(buildDir.parentDir / "src" / "sqlite-amalgamation-*"):
        result = d

  const program = """
{.compile("sqlite3.c", "-O1 -DSQLITE_THREADSAFE=$1 -DSQLITE_OMIT_LOAD_EXTENSION").}
import nimProjStatic
import nimProjStatic/private/sqlitecheck
echo "problem=[", sqliteProblem(), "]"
try:
  let ctx = newProjContext()
  echo "epsg=", ctx.databaseMetadata("EPSG.VERSION")
except ProjError as e:
  echo "raised=[", e.msg, "]"
"""

  proc runWith(amalgamation: string, threadsafe: int): string =
    let dir = createTempDir("nimProjStaticSqlite" & $threadsafe & "-", "")
    defer:
      removeDir(dir)
    let app = dir / "app".addFileExt(ExeExt)
    copyFile(amalgamation / "sqlite3.c", dir / "sqlite3.c")
    copyFile(amalgamation / "sqlite3.h", dir / "sqlite3.h")
    writeFile(dir / "app.nim", program % [$threadsafe])
    let (built, code) = execCmdEx(
      quoteShellCommand(
        [
          getCurrentCompilerExe(),
          "c",
          "--skipParentCfg",
          "--hints:off",
          "-d:nimProjStaticExternalSqlite",
          "-d:nimProjStaticNoAutoBuild",
          "-d:nimProjStaticDir=" & nimProjStaticDir,
          "--path:" & root / "src",
          "--nimcache:" & dir / "nimcache",
          "-o:" & app,
          dir / "app.nim",
        ]
      )
    )
    doAssert code == 0, built
    when defined(windows) and defined(gcc):
      let foreign = foreignCrtImports(app)
      doAssert foreign.len == 0, "from msvcrt.dll: " & $foreign
    let (output, ran) = execCmdEx(quoteShell(app))
    doAssert ran == 0, output
    result = output

  block external_sqlite:
    let amalgamation = findAmalgamation()
    if amalgamation.len == 0:
      echo "skipped: no SQLite source beside the native build"
    else:
      let fine = runWith(amalgamation, 1)
      doAssert "problem=[]" in fine, fine
      doAssert "epsg=v" in fine, fine
      let unsafe = runWith(amalgamation, 0)
      doAssert "SQLITE_THREADSAFE=0" in unsafe, unsafe
      doAssert "problem=[]" notin unsafe, unsafe
      # newProjContext refuses it with the same reason, before PROJ opens
      # its database (and so before any thread can use that SQLite).
      doAssert "raised=[the SQLite linked into this program was built with " &
        "SQLITE_THREADSAFE=0" in unsafe, unsafe
      doAssert "epsg=" notin unsafe, unsafe
else:
  echo "skipped: the external SQLite test requires a native compiler"
