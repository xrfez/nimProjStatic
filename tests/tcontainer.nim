# contrib/devcontainer, the container for people who use this repository, keeps
# up with CI: the same Nim and zig as ci.yml's `env:`, every system package CI
# installs (a line of ci.yml that ends in `# container: not needed` is left
# out), the READMEs name what is there, and CI builds it. CI's job `container`
# proves that the image builds and that the suite passes in it. Linux only: on
# Windows CI has the test programs without the source tree.
#
# Seen to fail with each of these, one at a time: another Nim or zig version in
# the Dockerfile, a package removed from its apt line, the Nim version removed
# from contrib/devcontainer/README.md, the link removed from README.md, the
# `docker build` line removed from ci.yml.

import std/unittest

when defined(linux):
  import std/[os, strutils]
  import fixtures

  proc installed(text: string): seq[string] =
    ## The packages of every `apt-get install` and `apt install` in `text`, with
    ## options before or after `install`, continuation lines included and
    ## comments left out.
    for line in text.replace("\\\n", " ").splitLines:
      if "# container: not needed" notin line:
        for command in line.multiReplace(("&&", ";"), ("|", ";")).split(';'):
          var manager, install = false
          for word in command.splitWhitespace:
            if word.startsWith("#"):
              break
            elif install and not word.startsWith("-"):
              result.add word
            elif word in ["apt", "apt-get"]:
              manager = true
            elif manager and word == "install":
              install = true

  proc value(text, key: string): string =
    ## What follows `key` on the line that starts with it, without quotes.
    for line in text.splitLines:
      if line.strip.startsWith(key):
        result = line.strip[key.len .. ^1].strip.strip(chars = {'\'', '"'})

suite "the container":
  when defined(linux):
    let
      root = testsDir.parentDir
      folder = root / "contrib" / "devcontainer"
      dockerfile = readFile(folder / "Dockerfile")
      ci = readFile(root / ".github" / "workflows" / "ci.yml")
      nim = dockerfile.value("ARG NIM_VERSION=")

    test "Nim and zig are CI's":
      for name in ["NIM_VERSION", "ZIG_VERSION"]:
        let
          theirs = ci.value(name & ":")
          ours = dockerfile.value("ARG " & name & "=")
        doAssert theirs.len > 0, "ci.yml has no " & name & " in env:"
        doAssert ours == theirs, "set ARG " & name & "=" & theirs &
          " in contrib/devcontainer/Dockerfile (it says '" & ours & "')"

    test "every package CI installs is there":
      let
        theirs = ci.installed
        ours = dockerfile.installed
      doAssert theirs.len > 0, "found no apt-get install in ci.yml"
      for package in theirs:
        doAssert package in ours, "add " & package & " to the apt-get install of " &
          "contrib/devcontainer/Dockerfile, or end ci.yml's line with `# container: not needed`"

    test "the READMEs tell of it":
      doAssert nim in readFile(folder / "README.md"),
        "name Nim " & nim & " in contrib/devcontainer/README.md"
      doAssert "contrib/devcontainer/README.md" in readFile(root / "README.md"),
        "link contrib/devcontainer/README.md from README.md"

    test "CI builds it":
      var built = false
      for line in ci.splitLines:
        let l = line.strip
        if not l.startsWith("#") and "docker build" in l and "contrib/devcontainer" in l:
          built = true
      doAssert built, "add `docker build ... contrib/devcontainer` to a job of ci.yml"
