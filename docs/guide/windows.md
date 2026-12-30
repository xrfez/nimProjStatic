# Building for Windows

## On Windows

Use 64-bit Nim and MinGW GCC on Windows x86-64. Nim's MinGW GCC 11.1 works. Put the
compiler's `bin` directory on your `PATH`. Clang from llvm-mingw works with
`--cc:clang`. If your program links other C or C++ libraries, their
[place in the program](#c-and-c-libraries-with-mingw-gcc) matters with MinGW GCC.
MinGW GCC needs the static `libpthread.a` archive, which Win32- or MCF-thread distributions
can omit if they ship without winpthreads.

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

### C and C++ libraries with MinGW GCC

PROJ runs on Windows' newer C runtime, UCRT. Nim's GCC 11.1 and many other MinGW GCCs were made
for the older `msvcrt.dll`. With such a GCC, link every static C or C++ library of your program
above `import nimProjStatic` in the main module:

```nim fragment
{.passL: "-LC:/libs/notes/lib -lnotes".} # your libraries
{.passL: "-static -lstdc++".} # only if one of them, or a .cpp file, is C++
import nimProjStatic
```

A module that links a library itself is imported above `nimProjStatic` too. Do not name the
library with `--passL` on the command line or in a `nim.cfg`: Nim puts those after the package's
libraries. C files that Nim compiles (`{.compile.}`) may stand anywhere.

A library that comes later can get some of its functions from `msvcrt.dll` and the others from
UCRT. The program compiles, then hangs or crashes when the library reads or writes a file, or at
`std::cout`. The same happens with `-lstdc++` below the import, and in a program with C++ code
that names no `-lstdc++` but links it statically (`nim cpp` with `--passL:-static`, `nim c` with
a `.cpp` file).

With the C++ library above the import, `std::cout`, `std::cin`, files, exceptions, `std::thread`
and `std::async` work. Plain `nim cpp` works without that line: it uses GCC's `libstdc++-6.dll`,
`libgcc_s_seh-1.dll` and `libwinpthread-1.dll`, which must be on the `PATH` or beside the program.

This was tried with Nim's GCC 11.1 under Wine, not on Windows. Wide streams (`std::wcout`,
`std::wifstream`) are untested. A MinGW GCC made for UCRT has one C runtime and needs none of this.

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
