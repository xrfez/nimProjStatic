## Checks that every Nim file is formatted as `nim fmt` leaves it.
## Seen to fail: the `code == 0` check with an extra space in a .nim, a .nims and a .nimble,
## each on its own; the test also fails with a PATH without nph (the check before it).

when defined(linux) and defined(amd64):
  import std/[os, osproc]

  let root = currentSourcePath().parentDir.parentDir
  let nph = findExe("nph")
  doAssert nph.len > 0,
    "install nph 0.7.0 from https://github.com/arnetheduck/nph/releases or use contrib/devcontainer"
  let (output, code) = execCmdEx(
    quoteShell(nph) & " --check config.nims nimProjStatic.nimble src tests tools",
    workingDir = root,
  )
  doAssert code == 0, "not formatted (run `nim fmt`):\n" & output
else:
  # The arm64 release has no working nph executable. The answer is the same everywhere.
  echo "formatting checked on Linux x86-64 only"
