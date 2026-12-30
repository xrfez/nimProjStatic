# Building for Windows

## On Windows

Use 64-bit Nim and MinGW GCC on Windows x86-64. Nim's MinGW GCC 11.1 works. Put the
compiler's `bin` directory on your `PATH`. Clang from llvm-mingw works with
`--cc:clang`. If your program also uses GCC's C++ standard library, use a MinGW GCC
toolchain that targets UCRT.

The first compile downloads the finished library with the `curl`, `tar` and `certutil` of
Windows 10 (version 1803 or newer). It needs no `sh` and no CMake, and it never builds PROJ
from source; see [on a Windows computer](../native-build.md#on-a-windows-computer).
If an older or incomplete build is in the way of a download, move or delete the folder
named by the compiler and try again.

**No library of the current recipe is published yet.** Until one is, the first compile stops
and says so. Build the library on Linux or WSL from a checkout of the same nimProjStatic
revision. Install Zig and the other
[source build tools](../native-build.md#when-it-runs), then run this from the checkout.

```sh
sh src/nimProjStatic/native/build.sh windows-x86_64
```

Copy the whole `build/windows-x86_64` folder to Windows, including `BUILD-INFO`, `include`
and `lib`. Pass its absolute path when you compile your program. A matching finished build
lets Nim compile and link without a shell.

```powershell
$proj = 'C:\libs\windows-x86_64'
nim c --cc:gcc "-d:nimProjStaticDir=$proj" app.nim
```

## Cross-build from Linux

Use [Zig](https://ziglang.org) as the C compiler and linker for Windows x86-64.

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

The first such compile obtains the Windows library as described in
[the native build](../native-build.md#when-it-runs).

In a checkout of this package, `nim buildNativeWindows` builds the libraries ahead of time and
`nim windowsTests` cross-builds the test programs into `tests/bin/windows`.
