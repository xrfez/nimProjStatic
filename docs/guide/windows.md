# Building for Windows

A Windows x86-64 program is cross-built from Linux with [zig](https://ziglang.org). The
Windows libraries are compiled by zig, so the Nim program must be compiled with zig as its C
compiler and linker too (zig's C++ runtime is libc++).

Make a script named `zigcc`, executable and on your `PATH` (a checkout of this package has one
in [tools/zigcc](../../tools/zigcc)):

```sh
#!/bin/sh
exec zig cc "$@"
```

Then:

```sh
nim c --os:windows --cpu:amd64 --cc:clang --clang.exe:zigcc --clang.linkerexe:zigcc \
  --passC:"-target x86_64-windows-gnu" --passL:"-target x86_64-windows-gnu" app.nim
```

The first such compile builds PROJ for Windows, as the
[first compile](getting-started.md#the-first-compile) does for Linux. The executable imports
only KERNEL32, SHELL32, WS2_32 and the universal C runtime.

In a checkout of this package, `nim buildNativeWindows` builds the libraries ahead of time and
`nim windowsTests` cross-builds the test programs into `tests/bin/windows`.
