# Building for Windows

## On Windows

Use 64-bit Nim and MinGW GCC on Windows x86-64. Nim's MinGW GCC 11.1 works. Put the
compiler's `bin` directory on your `PATH`. Clang from llvm-mingw works with
`--cc:clang`. For C++ code in the same program, see
[C++ and iostream](#c-and-iostream-with-mingw-gcc).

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

### C++ and iostream with MinGW GCC

PROJ runs on Windows' newer C runtime, UCRT. Nim's GCC 11.1 and many other MinGW GCCs were made
for the older `msvcrt.dll`. The package links such a program so that its C code, its threads
and Nim itself use UCRT. GCC's C++ library is linked after that, and `iostream` depends on how:

| Your program | `iostream` |
|---|---|
| `nim cpp` as it is, with `libstdc++-6.dll` | works. The program needs GCC's `libstdc++-6.dll`, `libgcc_s_seh-1.dll` and `libwinpthread-1.dll` on its `PATH` or beside it |
| `nim cpp` with `--passL:-static`, or `nim c` with a `.cpp` file | hangs at the first `std::cout`, unless the C++ library comes first |

To put the C++ library first, write this above `import nimProjStatic` in the main module:

```nim fragment
{.passL: "-static -lstdc++".}
import nimProjStatic
```

Then `std::cout`, `std::cin`, files, exceptions, `std::thread` and `std::async` work in both.
This was tried with Nim's GCC 11.1 under Wine, not on Windows. Wide streams (`std::wcout`,
`std::wifstream`) are untested. A MinGW GCC made for UCRT has one C runtime and needs none of this.

A MinGW GCC built without shared libraries may stop the link with `cannot find -lgcc_eh`.
Make an empty library of that name with `ar rcs libgcc_eh.a` and pass its folder with
`--passL:-L<folder>`.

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
