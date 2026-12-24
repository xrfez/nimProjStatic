# contrib/devcontainer, the container for people who use this repository, keeps
# up with CI: the same Nim, zig and nph as ci.yml's top-level `env:`, every system
# package CI installs (a line of ci.yml that ends in `# container: not needed`
# is left out), the READMEs name what is there, and CI builds it. CI's job
# `container` proves that the image builds and that the suite passes in it.
# Linux only: on Windows CI has the test programs without the source tree.
#
# Seen to fail with each of these, one at a time: another Nim or zig version in
# the Dockerfile, a package removed from its apt line, the Nim version removed
# from contrib/devcontainer/README.md, the link removed from README.md, the
# `docker build` line removed from ci.yml, a job `env:` pinning NIM_VERSION
# under a different top-level one, a commented-out `apt-get install` split on
# `&&`, and a link to contrib/devcontainer/README.md.old. Broke one guard at a
# time: envValue's top-level `env:` gate, installed's comment strip before the
# command split, and linksTo's destination boundary. Also seen to fail with
# a different nph version in the Dockerfile and with docker build appearing
# only after an inline comment marker in ci.yml.

import std/unittest

when defined(linux):
  import std/[os, strutils]
  import fixtures

  proc installed(text: string): seq[string] =
    ## The packages of every `apt-get install` and `apt install` in `text`, with
    ## options before or after `install`, continuation lines included and
    ## comments left out before commands are split.
    for line in text.replace("\\\n", " ").splitLines:
      if "# container: not needed" notin line:
        let code = line.split('#', 1)[0]
        for command in code.multiReplace(("&&", ";"), ("|", ";")).split(';'):
          var manager, install = false
          for word in command.splitWhitespace:
            if install and not word.startsWith("-"):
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

  proc envValue(text, key: string): string =
    ## What follows `key` in the top-level `env:` block, without quotes.
    var inEnv = false
    for line in text.splitLines:
      if line.len > 0:
        if line[0] notin {' ', '\t'}:
          inEnv = line.strip == "env:"
        elif inEnv and line.strip.startsWith(key):
          result = line.strip[key.len .. ^1].strip.strip(chars = {'\'', '"'})

  proc linksTo(text, dest: string): bool =
    ## True when a Markdown link in `text` has exactly `dest` as its destination.
    ("](" & dest & ")") in text or ("](" & dest & " ") in text or
      ("](<" & dest & ">)") in text

suite "the container":
  when defined(linux):
    let
      root = testsDir.parentDir
      folder = root / "contrib" / "devcontainer"
      dockerfile = readFile(folder / "Dockerfile")
      ci = readFile(root / ".github" / "workflows" / "ci.yml")
      nim = dockerfile.value("ARG NIM_VERSION=")

    test "Nim, zig and nph are CI's":
      for name in ["NIM_VERSION", "ZIG_VERSION", "NPH_VERSION"]:
        let
          theirs = ci.envValue(name & ":")
          ours = dockerfile.value("ARG " & name & "=")
        doAssert theirs.len > 0, "ci.yml has no " & name & " in env:"
        doAssert ours == theirs,
          "set ARG " & name & "=" & theirs &
            " in contrib/devcontainer/Dockerfile (it says '" & ours & "')"

    test "a job env does not set the version":
      let
        later =
          "env:\n  NIM_VERSION: '2.4.3'\n  ZIG_VERSION: '0.17.1'\n" &
          "jobs:\n  gcc14:\n    env:\n      NIM_VERSION: '2.4.2'\n"
        earlier =
          "jobs:\n  gcc14:\n    env:\n      ZIG_VERSION: '9.9.9'\n" &
          "env:\n  NIM_VERSION: '2.4.3'\n  ZIG_VERSION: '0.17.1'\n"
      doAssert later.envValue("NIM_VERSION:") == "2.4.3",
        "job NIM_VERSION 2.4.2 overrode the top-level 2.4.3"
      doAssert later.envValue("ZIG_VERSION:") == "0.17.1"
      doAssert earlier.envValue("NIM_VERSION:") == "2.4.3"
      doAssert earlier.envValue("ZIG_VERSION:") == "0.17.1",
        "job ZIG_VERSION 9.9.9 overrode the top-level 0.17.1"

    test "every package CI installs is there":
      let
        theirs = ci.installed
        ours = dockerfile.installed
      doAssert theirs.len > 0, "found no apt-get install in ci.yml"
      for package in theirs:
        doAssert package in ours,
          "add " & package & " to the apt-get install of " &
            "contrib/devcontainer/Dockerfile, or end ci.yml's line with `# container: not needed`"

    test "a commented-out apt line counts for nothing":
      let text = "# apt-get update && apt-get install -y jq\napt-get install -y cmake\n"
      doAssert "jq" notin text.installed, "a commented-out apt-get install required jq"
      doAssert "cmake" in text.installed

    test "the READMEs tell of it":
      doAssert nim in readFile(folder / "README.md"),
        "name Nim " & nim & " in contrib/devcontainer/README.md"
      doAssert linksTo(readFile(root / "README.md"), "contrib/devcontainer/README.md"),
        "link contrib/devcontainer/README.md from README.md"

    test "the README link is the file itself":
      doAssert(
        not linksTo(
          "[old](contrib/devcontainer/README.md.old)", "contrib/devcontainer/README.md"
        ),
        "a link to README.md.old counted as the README",
      )
      doAssert linksTo(
        "[contrib/devcontainer](contrib/devcontainer/README.md)",
        "contrib/devcontainer/README.md",
      )

    test "CI builds it":
      var built = false
      for line in ci.splitLines:
        let command = line.split('#', 1)[0]
        built =
          built or ("docker build" in command and "contrib/devcontainer" in command)
      doAssert built, "add `docker build ... contrib/devcontainer` to a job of ci.yml"
