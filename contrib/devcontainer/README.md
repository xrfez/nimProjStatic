# A minimal container for building and testing nimProjStatic

This folder holds a small, self-contained build environment: what the project's CI uses, and
nothing more. CI builds it and runs the tests in it; to work in it yourself, put it where you need it.

- `Dockerfile`: Ubuntu 24.04, gcc, CMake, Ninja, Nim 2.4.4 (the version CI uses), zig for the
  Windows cross-build, and nph 0.7.0 for formatting (x86-64 only).
- `devcontainer.json`: opens the repository in that container (VS Code, Cursor, or any editor
  that reads devcontainer files) and builds PROJ.

Building PROJ downloads its sources, so the first build needs the network.

## With an editor that supports dev containers

1. Copy this folder to `.devcontainer/` at the repository's root:
   `cp -r contrib/devcontainer .devcontainer`
2. Open the repository and choose "Reopen in Container".

## With Docker alone

The same on Linux, macOS (Intel and Apple) and Windows (PowerShell):

    docker build -t nimprojstatic-dev contrib/devcontainer
    docker run --rm -it --init -v "${PWD}:/src" -w /src nimprojstatic-dev bash

On Linux, when `id -u` does not say 1000, build it with your own numbers, or the container cannot write
into the folder: `docker build -t nimprojstatic-dev --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) contrib/devcontainer`

On Windows the build is quicker with the repository inside WSL than on a Windows drive. The container is Linux on
every system: what runs only on Windows is tested by CI.

A `build/` folder made outside the container is reused when it is a finished build of this recipe
for this system.

## Inside the container

    nim buildNative             # optional: the first compile builds PROJ anyway
    nim test                    # the test suite
    nim testRelease             # in release and danger builds
    nim c --skipParentCfg -r --hints:off -o:tests/bin/tester tests/tester.nim tgrids   # one test file
    nim fmt                     # format the Nim sources (x86-64 only)
    nim docs                    # the HTML documentation
    nim buildNativeWindows      # PROJ for Windows x86-64
    nim windowsTests            # the test programs for Windows (not run)
