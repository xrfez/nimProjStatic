# contrib/devcontainer, the container for people who use this repository, keeps
# up with CI: the same Nim, zig and nph as ci.yml's top-level `env:`, every system
# package CI installs (a line of ci.yml that ends in `# container: not needed`
# is left out), the READMEs name what is there, and CI builds it. CI's job
# `container` proves that the image builds and that the suite passes in it.
# Linux only: these checks need the repository's Linux container configuration.
#
# Nim's archive: .github/actions/nim and the Dockerfile name the same two places,
# ci.yml and the Dockerfile the same version, nightly tag and checksums, and the
# oldest Nim of ci.yml is the nimble file's.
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
#
# zig in native.yml, which builds the finished libraries: seen to fail with another
# version there, and with a second line `version:`.
# Seen to fail with llvm removed from either the Windows cross job or the image.
#
# Nim's archive, seen to fail with each of these, one at a time: a nightly tag of
# another series, a checksum that is no SHA-256 (each of the three), another
# checksum in the Dockerfile, another OLDEST_NIM_VERSION, `setup-nim-action` or a
# download from nim-lang.org in ci.yml, one job without the action, and each of
# the two places renamed in the action and in the Dockerfile, and with the setup
# step taken out of the job nimble-install (the count is seven). Also with the
# archive's `sha256sum` check taken out of the action or of the Dockerfile, with
# either line commented out, with `|| true` after either check, with the `exit 1`
# of the action gone, and with `&& test -n "$good"` gone from the Dockerfile.
# The macOS archive check fails without either checksum, with the action left out of the
# job `macos-intel`, and with the action's shasum or its test for macOS gone. The name of
# that job's program: seen to fail with nimproj-example.nim, which Nim refuses.

import std/unittest

when defined(linux):
  import std/[os, sequtils, strutils]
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

  proc isSha256(text: string): bool =
    text.len == 64 and text.allCharsInSet({'0' .. '9', 'a' .. 'f'})

  proc isNightly(tag, version: string): bool =
    ## True when `tag` names a nightlies release of the series of `version`.
    let parts = version.split('.')
    parts.len == 3 and ("-version-" & parts[0] & "-" & parts[1] & "-") in tag

  proc uncommented(text: string): string =
    ## `text` without the lines that are a comment.
    text.splitLines.filterIt(not it.strip.startsWith("#")).join("\n")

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

    test "the native archives are built with CI's zig":
      let
        native = readFile(root / ".github" / "workflows" / "native.yml")
        versions = native.splitLines.filterIt(it.strip.startsWith("version:"))
        theirs = ci.envValue("ZIG_VERSION:")
      doAssert versions.len == 1,
        "native.yml has " & $versions.len & " lines `version:`, not the one of setup-zig"
      doAssert versions[0].value("version:") == theirs,
        "set zig's version: '" & theirs & "' in .github/workflows/native.yml (it says" &
          versions[0].strip[len("version:") .. ^1] & ")"

    test "Nim's archive is pinned, and the same in the image":
      for name in ["NIM_NIGHTLY", "NIM_SHA256_LINUX_X64", "NIM_SHA256_LINUX_ARM64"]:
        let
          theirs = ci.envValue(name & ":")
          ours = dockerfile.value("ARG " & name & "=")
        if name == "NIM_NIGHTLY":
          doAssert isNightly(theirs, ci.envValue("NIM_VERSION:")),
            "set NIM_NIGHTLY in ci.yml's env: to the nightlies release of NIM_VERSION" &
              " (it says '" & theirs & "')"
        else:
          doAssert isSha256(theirs),
            "set " & name & " in ci.yml's env: to the archive's SHA-256 (it says '" &
              theirs & "')"
        doAssert ours == theirs,
          "set ARG " & name & "=" & theirs &
            " in contrib/devcontainer/Dockerfile (it says '" & ours & "')"

    test "the oldest Nim's archive is the nimble file's version":
      var oldest = ""
      for line in readFile(root / "nimProjStatic.nimble").splitLines:
        if line.startsWith("requires \"nim >= "):
          oldest = line.split(">= ", 1)[1].strip(chars = {'"'})
      let pinned = ci.envValue("OLDEST_NIM_VERSION:")
      doAssert oldest.len > 0 and pinned == oldest,
        "the nimble file says nim >= " & oldest & ": set OLDEST_NIM_VERSION (it says '" &
          pinned & "'), OLDEST_NIM_NIGHTLY and OLDEST_NIM_SHA256 in ci.yml's env:"
      doAssert isNightly(ci.envValue("OLDEST_NIM_NIGHTLY:"), oldest),
        "set OLDEST_NIM_NIGHTLY to the nightlies release of " & oldest
      doAssert isSha256(ci.envValue("OLDEST_NIM_SHA256:")),
        "set OLDEST_NIM_SHA256 to the SHA-256 of nim-" & oldest & "-linux_x64.tar.xz"

    test "CI gets Nim through the action":
      doAssert "setup-nim-action" notin ci, "use ./.github/actions/nim in ci.yml"
      let jobs = ci.split("\n  windows-native:\n", 1)
      let otherJobs = jobs[0] & jobs[^1].split("\n  container:", 1)[^1]
      doAssert "nim-lang.org/download" notin otherJobs,
        "download Nim in .github/actions/nim or the native Windows job"
      doAssert ci.count("uses: ./.github/actions/nim\n") == 9,
        "each of the nine Unix jobs using a pinned Nim archive uses ./.github/actions/nim"
      for name in ["NIM_SHA256_MACOSX_ARM64", "NIM_SHA256_MACOSX_X64"]:
        doAssert isSha256(ci.envValue(name & ":")),
          "set " & name & " in ci.yml's env: to the archive's SHA-256"

    test "the Intel Mac job's program has a name Nim takes":
      let program = ci.value("example=")
      doAssert program.splitFile.name.validIdentifier,
        "name the program in ci.yml by a Nim identifier (it says '" & program & "')"

    test "the action and the image ask the same two places and stop on a bad archive":
      let action = readFile(root / ".github" / "actions" / "nim" / "action.yml")
      for place in [
        "https://nim-lang.org/download/",
        "https://github.com/nim-lang/nightlies/releases/download/",
      ]:
        doAssert place in action, "name " & place & " in .github/actions/nim/action.yml"
        doAssert place in dockerfile,
          "name " & place & " in contrib/devcontainer/Dockerfile"
      # A mismatch must not pass: the check ends the loop only when it succeeds, and
      # nothing is unpacked unless a good archive was found.
      let live = action.uncommented
      doAssert "check=(sha256sum --check --strict -)" in live and
        "$archive\" | \"${check[@]}\"; then" in live,
        "stop on a wrong SHA-256 in .github/actions/nim/action.yml"
      doAssert "if [ \"$RUNNER_OS\" = macOS ]; then\n" &
        "          check=(shasum -a 256 --check --strict -)" in live,
        "use shasum on macOS in .github/actions/nim/action.yml"
      doAssert "/tmp/nim.tar.xz\" | sha256sum --check --strict -; then" in
        dockerfile.uncommented,
        "stop on a wrong SHA-256 in contrib/devcontainer/Dockerfile"
      doAssert "test -n \"$good\"" in dockerfile.uncommented,
        "test that a good archive was found in contrib/devcontainer/Dockerfile"
      let gate = live.find("if [ -z \"$good\" ]")
      doAssert gate >= 0 and "exit 1" in live[
        gate ..< live.find("\n        fi\n", gate)
      ], "exit 1 when no archive was good in .github/actions/nim/action.yml"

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

    test "the Windows cross job installs LLVM":
      let job = ci.split("\n  windows-cross:\n")[^1].split("\n  windows-run:\n")[0]
      doAssert "llvm" in job.installed, "install llvm in the windows-cross job"

    # Seen to fail before the native Windows job and artifact were added.
    test "native Windows tests use the cross-built library and pinned tools":
      let jobs = ci.split("\n  windows-native:\n", 1)
      doAssert jobs.len == 2, "add the windows-native job to ci.yml"
      let job = jobs[1].split("\n  container:", 1)[0].uncommented
      doAssert job.value("needs:") == "windows-cross"
      doAssert job.value("runs-on:") == "windows-latest"
      for name in ["NIM_SHA256_WINDOWS_X64", "MINGW64_SHA256"]:
        doAssert job.value(name & ":").isSha256, "pin " & name & " in windows-native"
      let cross =
        jobs[0].split("\n  windows-cross:\n")[^1].split("\n  windows-run:\n")[0]
      doAssert "name: windows-native-build" in cross and
        "name: windows-native-build" in job,
        "pass the native build artifact between jobs"

    # Seen to fail with each of the four taken out of ci.yml, one at a time, and with the
    # job's limit moved to a step.
    test "a crash of the example on Windows is reported, and a hang ends":
      let
        job = ci.split("\n  windows-native:\n", 1)[^1].split("\n  container:", 1)[0]
        example = job.uncommented.split(
          "\n      - name: Build and run the README example", 1
        )[^1].split("\n      - name:", 1)[0]
        preference = example.find("$PSNativeCommandUseErrorActionPreference = $false\n")
      doAssert job.split("\n    steps:\n", 1)[0].value("timeout-minutes:") == "45",
        "give the job windows-native timeout-minutes: 45, before its steps"
      doAssert example.value("timeout-minutes:").split('#')[0].strip == "15",
        "give the example's step timeout-minutes: 15, so that the tests still run"
      doAssert preference >= 0 and preference < example.find("where.exe nim"),
        "let the example's step go on after a failed program: start it with " &
          "$PSNativeCommandUseErrorActionPreference = $false"
      doAssert "@() | & $gdb -nx -batch " in example,
        "run gdb with -batch and an empty input"

    # Seen to fail with each id and each part of the condition taken out of ci.yml, one at
    # a time.
    test "the tests on Windows run after a failed example, not without their tools":
      let
        job = ci.split("\n  windows-native:\n", 1)[^1].split("\n  container:", 1)[0]
        steps = job.uncommented.split("\n      - ")
      for (id, start) in {
        "download": "uses: actions/download-artifact@",
        "install": "name: Install 64-bit Nim",
      }:
        let named = steps.filterIt(it.startsWith(start))
        doAssert named.len == 1 and named[0].value("id:") == id,
          "give the step `" & start & "` of windows-native `id: " & id & "`"
      let suites = steps.filterIt(it.startsWith("name: Run the test suite"))
      doAssert suites.len == 1, "run the test suite in one step of windows-native"
      doAssert suites[0].value("if:") ==
        "${{ !cancelled() && steps.download.outcome == 'success' && " &
        "steps.install.outcome == 'success' }}",
        "run windows-native's test suite after a failed example, not without the " &
          "download and the installation (its `if:` says " & suites[0].value("if:") & ")"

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
