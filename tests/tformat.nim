## Checks that every Nim file is formatted as `nim fmt` leaves it.
## Seen to fail after adding an extra space to an import in src/nimProjStatic.nim.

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
  # The arm64 release has no working nph executable. Windows CI has no source tree.
  echo "formatting checked on Linux x86-64 only"
