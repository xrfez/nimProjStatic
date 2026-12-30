## Checks the macOS link command on Linux and the grid directory's case on macOS.
## Seen to fail on Linux without the macOS target, libc++, the early PROJ archive
## or the underscored `-u` symbol, if the shared library repeats the PROJ archive,
## and if the bundled SQLite archive stays in the external SQLite link. Seen to
## crash on a Mac (exit 139) without those two early-link lines. Those Mac link
## guards were not tried on the Mac.

when defined(linux):
  import std/[assertions, json, os, osproc, strutils, tempfiles]

  block macos_link:
    let
      root = currentSourcePath().parentDir.parentDir
      script = root / "src" / "nimProjStatic" / "native" / "build.sh"
      dir = createTempDir("nimProjStaticMac-", "")
      app = dir / "app.nim"
    defer:
      removeDir(dir)
    writeFile(app, "import nimProjStatic\necho projVersion()\n")
    for (cpu, target) in [("arm64", "macos-aarch64"), ("amd64", "macos-x86_64")]:
      let native = dir / target
      createDir(native / "include")
      createDir(native / "lib")
      let (stamp, status) =
        execCmdEx(quoteShellCommand(["sh", script, "--stamp", target]))
      doAssert status == 0, stamp
      writeFile(native / "BUILD-INFO", stamp)
      for name in [
        "include/proj.h", "include/geodesic.h", "lib/libproj.a", "lib/libtiff.a",
        "lib/libz.a", "lib/libsqlite3.a",
      ]:
        writeFile(native / name, "")
      for mode in ["console", "lib", "staticlib"]:
        for external in [false, true]:
          let cache = dir / cpu & "-" & mode & "-" & $external
          var args = @[
            getCurrentCompilerExe(),
            "c",
            "--skipParentCfg",
            "--hints:off",
            "--os:macosx",
            "--cpu:" & cpu,
            "--app:" & mode,
            "--compileOnly",
            "--nimcache:" & cache,
            "--path:" & root / "src",
            "-d:nimProjStaticNoAutoBuild",
            "-d:nimProjStaticDir=" & native,
            "-o:" & dir / "app",
          ]
          if external:
            args.add "-d:nimProjStaticExternalSqlite"
          args.add app
          let (output, code) = execCmdEx(quoteShellCommand(args))
          doAssert code == 0, output
          let link = parseFile(cache / "app.json")["linkcmd"].getStr
          if mode == "staticlib":
            # Nim builds an archive of its own objects. The caller links PROJ.
            doAssert "libproj.a" notin link and " -lc++" notin link, link
          else:
            doAssert " -lc++" in link and " -lstdc++" notin link, link
            doAssert link.count("libproj.a") == 1, link
            doAssert link.find("libproj.a") < link.find("libtiff.a"), link
            doAssert link.find("libtiff.a") < link.find("libz.a"), link
            doAssert ("libsqlite3.a" in link) == not external, link
            let proj = native / "lib" / "libproj.a"
            doAssert proj in link, link
            if mode == "lib":
              doAssert "-Wl,-u,_proj_context_create" in link, link
              doAssert link.find(proj) < link.find(".nim.c.o"), link
            else:
              doAssert "-Wl,-u,_proj_context_create" notin link, link
elif defined(macosx):
  import std/[assertions, os, tempfiles]
  import nimProjStatic
  import fixtures

  block grid_directory_case:
    let
      dir = createTempDir("nimProjStaticMac-", "")
      grid = "us_noaa_conus.tif"
      onDisk = dir / "Grids"
      named = dir / "grids"
    defer:
      removeDir(dir)
    createDir(onDisk)
    copyFile(gridDir / grid, onDisk / grid)
    if dirExists(named):
      let t = newProjContext([named]).newTransformer(
          "+proj=longlat +ellps=clrk66 +nadgrids=" & grid & " +type=crs", "EPSG:4269"
        )
      let p = t.transform(Coord(x: -98.0, y: 30.0))
      doAssert p.x != -98.0,
        "the grid in a directory named with different case was unused"
    else:
      echo "skipped: the temporary volume has case-sensitive names"
