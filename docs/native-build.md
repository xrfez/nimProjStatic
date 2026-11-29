# The native build

`src/nimProjStatic/native/build.sh [TARGET] [OUTDIR]` builds four static libraries and
copies their headers:

| Library | Version | How |
|---|---|---|
| `libsqlite3.a` | SQLite 3.54.1 | the amalgamation, `-DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_RTREE` |
| `libz.a` | zlib 1.3.1 | its 15 sources compiled directly (zlib's CMake fails under zig's resource compiler) |
| `libtiff.a` | libtiff 4.7.1 | CMake, the deflate codec only, no tools |
| `libproj.a` | PROJ 9.9.0 | CMake, see below |

Each archive is downloaded once into `build/downloads/` and must match the SHA-256 pinned in
the script; a mismatch is refused and the next URL tried. The script also compiles a
`sqlite3` program for the building machine (`build/host/`): PROJ's build uses it to turn its
SQL files into `proj.db`.

PROJ's CMake options:

- `EMBED_RESOURCE_FILES=ON`: `proj.db` and PROJ's small init files go inside the library.
- `USE_ONLY_EMBEDDED_RESOURCE_FILES=OFF`: ON would compile out all file access, and no grid
  file could be read. Instead, every context points PROJ at the embedded database
  explicitly and gives PROJ its own search path, so no file outside the grid directories is
  read (see `src/nimProjStatic/private/core.nim`).
- `EMBED_PROJ_DATA_PATH=OFF`: no path of the building machine is compiled in.
- `ENABLE_CURL=OFF`: no network code. `ENABLE_TIFF=ON`: GeoTIFF grids.
- `BUILD_SHARED_LIBS=OFF`, `CMAKE_POSITION_INDEPENDENT_CODE=ON`, no apps, tests or examples.

The result, in `OUTDIR` (default `build/<target>/` beside `nimProjStatic.nimble`):

```
BUILD-INFO      versions; the Nim code refuses a build of another PROJ release
include/        proj.h, sqlite3.h, zlib.h, ...
lib/            libproj.a libtiff.a libz.a libsqlite3.a
```

`src/nimProjStatic/private/abi.nim` finds that directory at compile time (or takes
`-d:nimProjStaticDir=DIR`), stops with an error naming the build command when it is
missing, and links:

- Linux: the four archives, `-lstdc++ -lm -lpthread -ldl`
- Windows: the four archives, `-lc++ -lshell32 -lole32` (zig's libc++)

Targets: `linux-x86_64` and `linux-aarch64` (on a machine of that kind, with its `cc` and
`c++`), `windows-x86_64` (from Linux, with zig: a toolchain file in the build tree sets
`zig cc`/`zig c++ -target x86_64-windows-gnu`).

Environment: `CC`, `CXX` (Linux compilers), `JOBS` (parallel jobs, default all cores),
`KEEP_WORK=1` (keep the build trees in `OUTDIR/work`).
