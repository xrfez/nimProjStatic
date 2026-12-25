## A wrapped signature keeps its doc comment, and a public entry with none
## is named in the error. Linux only: Windows CI has the tests without tools/.
## Restoring the forward scan lets the bare entries steal adjacent comments.
## Deferring cleanup after the copy leaks the directory when the manifest is missing.
## A Nim without `jsondoc --raw`, which tools/apidoc.nim needs (2.2.0), skips the
## file and says so, unless it is the Nim ci.yml names (`NIM_VERSION`): then the test
## fails. Seen to skip with the probe asking for a switch no Nim has. Seen to fail with
## the probe forced to that branch under the Nim ci.yml names, and to skip when that
## check is removed.

import std/unittest

when defined(linux):
  import std/[os, osproc, strutils, tempfiles]
  import fixtures
  import ../tools/apidoc

  let repo = testsDir.parentDir

  proc ciNim(root: string): string =
    ## The Nim version CI uses: `NIM_VERSION` in the top-level `env:` of ci.yml.
    var inEnv = false
    for line in lines(root / ".github" / "workflows" / "ci.yml"):
      if not line.startsWith(" "):
        inEnv = line == "env:"
      elif inEnv and line.strip.startsWith("NIM_VERSION:"):
        result = line.split(':', 1)[1].strip(chars = {' ', '\'', '"'})
    doAssert result.len > 0, "ci.yml has no NIM_VERSION in its top-level env:"

  # --version ends the run at once, after the switches before it were read.
  let probe = execCmdEx(
    quoteShell(getCurrentCompilerExe()) &
      " jsondoc --skipParentCfg --skipUserCfg --raw --version"
  )
  if "invalid command line option: '--raw'" in probe.output:
    # A Nim CI runs must not skip unseen: its job would pass without a test.
    doAssert NimVersion != ciNim(repo),
      "Nim " & NimVersion & " has no `jsondoc --raw`, and CI tests with it"
    echo "apidoc not tested: Nim ", NimVersion, " has no `jsondoc --raw`"
    quit(QuitSuccess)

  proc replaceOnce(path, old, replacement: string) =
    var text = readFile(path)
    let at = text.find(old)
    doAssert at >= 0, "missing text in " & path
    doAssert text.find(old, at + old.len) < 0, "text occurs twice in " & path
    text[at ..< at + old.len] = replacement
    writeFile(path, text)

  proc dropFence(page, name: string): string =
    let a = page.find("### `" & name & "`")
    doAssert a >= 0, name
    let openFence = page.find("```", a)
    doAssert openFence >= 0, name
    let closeFence = page.find("```", openFence + 3)
    doAssert closeFence >= 0, name
    result = page[0 ..< openFence] & page[closeFence + 3 .. ^1]

suite "apidoc":
  when defined(linux):
    let pkg = createTempDir("tapidoc-", "")
    defer:
      removeDir(pkg)
    copyDir(repo / "src", pkg / "src")
    copyFile(repo / "nimProjStatic.nimble", pkg / "nimProjStatic.nimble")
    test "wrapped signature keeps its comment":
      let baseline = apiText(repo)
      replaceOnce(
        pkg / "src/nimProjStatic/transform.nim",
        "proc betterAnywhere*(t: Transformer): lent seq[Operation] =",
        "proc betterAnywhere*(\n    t:\n    Transformer): lent seq[Operation] =",
      )
      let page = apiText(pkg)
      check(dropFence(page, "betterAnywhere") == dropFence(baseline, "betterAnywhere"))
      check("strictly more accurate somewhere" in page)
    test "a public entry without a comment is named":
      replaceOnce(
        pkg / "src/nimProjStatic/context.nim",
        "proc projVersion*(): string =\n" &
          "  ## The PROJ release compiled into this package, such as \"9.9.0\".\n",
        "proc projVersion*(): string =\n",
      )
      var msg = ""
      try:
        discard apiText(pkg)
      except ValueError as e:
        msg = e.msg
      check("projVersion" in msg)
    let context = "src/nimProjStatic/context.nim"
    let original = readFile(repo / context)
    for (insertion, name) in [
      (
        """
const
  BareConst* = 1
  NextConst* = 2
    ## Documents NextConst.
    ## A second line.
""",
        "BareConst",
      ),
      (
        """
type BareType* = object
  field*: int
    ## Documents the field.
""",
        "BareType",
      ),
      (
        """
proc a*(): int = 3
proc b*(): int =
  ## Documents b.
  4
""", "a",
      ),
    ]:
      test name & " cannot borrow a comment":
        writeFile(pkg / context, original & "\n" & insertion)
        var msg = ""
        try:
          discard apiText(pkg)
        except ValueError as e:
          msg = e.msg
        check(msg == name & " has no doc comment")
