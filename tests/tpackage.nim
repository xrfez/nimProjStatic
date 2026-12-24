## An installed package holds only what is below `srcDir`, so LICENSE and
## THIRD-PARTY.md travel as copies in src/nimProjStatic/. No Nimble and no
## network: the installation itself is not tested here. Seen to fail with a
## line added to a copy, a copy removed, and `srcDir` changed to ".".
## Left out on Windows, where CI has only tests/.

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

  block sourceDir:
    var version, author, description, license, srcDir: string

    template requires(dependency: string) =
      discard

    template task(name: untyped, description: string, body: untyped) =
      discard

    include "../nimProjStatic.nimble"

    doAssert srcDir == "src", "srcDir must stay \"src\": callers find the module by it"
