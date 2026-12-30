## An installed package holds only what is below `srcDir`, so LICENSE and
## THIRD-PARTY.md travel as copies in src/nimProjStatic/. No Nimble and no
## network: the installation itself is not tested here. Seen to fail with a
## line added to a copy, a copy removed, and `srcDir` changed to ".".
## The files of native/ are there too, seen to fail with fetch.nims or a .cpp moved away.
## Nimble installs every file below srcDir unless the nimble file says otherwise, and a
## variable that does so (`installExt`, `skipFiles`) does not compile here.
## Left out on Windows: the answer is the same on every system.

when not defined(windows):
  import std/[assertions, os]
  import fixtures

  block notices:
    for name in ["LICENSE", "THIRD-PARTY.md"]:
      let copy = "src/nimProjStatic/" & name
      let package = testsDir.parentDir
      doAssert fileExists(package / copy) and
        readFile(package / copy) == readFile(package / name),
        "copy " & name & " at the root to " & copy

  block nativeScripts:
    for name in [
      "build.sh", "pack.sh", "fetch.nims", "windows-new-delete.cpp",
      "windows-exception-globals.cpp", "windows-ucrt.cpp",
    ]:
      doAssert fileExists(testsDir.parentDir / "src/nimProjStatic/native" / name),
        "native/" & name & " is gone from src/nimProjStatic"

  block sourceDir:
    var version, author, description, license, srcDir: string

    template requires(dependency: string) =
      discard

    template task(name: untyped, description: string, body: untyped) =
      discard

    include "../nimProjStatic.nimble"

    doAssert srcDir == "src", "srcDir must stay \"src\": callers find the module by it"
