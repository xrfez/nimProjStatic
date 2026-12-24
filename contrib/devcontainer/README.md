# A minimal container for building and testing nimProjStatic

This folder holds a small, self-contained build environment: what the project's CI uses, and
nothing more. CI builds it and runs the tests in it; to work in it yourself, put it where you need it.

- `Dockerfile`: Ubuntu 24.04, gcc, CMake, Ninja, Nim 2.4.2 (the version CI uses) and zig for the
  Windows cross-build.
- `devcontainer.json`: opens the repository in that container (VS Code, Cursor, or any editor
  that reads devcontainer files) and builds PROJ.

Building PROJ downloads its sources, so the first build needs the network.

## With an editor that supports dev containers

1. Copy this folder to `.devcontainer/` at the repository's root:
   `cp -r contrib/devcontainer .devcontainer`
2. Open the repository and choose "Reopen in Container".

## With Docker alone

    docker build -t nimprojstatic-dev --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) contrib/devcontainer
    docker run --rm -it --init -v "$PWD":/src -w /src nimprojstatic-dev bash

A `build/` folder made outside the container is reused as it stands: if it comes from another
system, remove it first.

## Inside the container

    nim buildNative             # optional: the first compile builds PROJ anyway
    nim test                    # the test suite
    nim testRelease             # in release and danger builds
    nim c --skipParentCfg -r --hints:off -o:tests/bin/tester tests/tester.nim tgrids   # one test file
    nim docs                    # the HTML documentation
    nim buildNativeWindows      # PROJ for Windows x86-64
    nim windowsTests            # the test programs for Windows (not run)
