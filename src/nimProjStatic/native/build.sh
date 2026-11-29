#!/bin/sh
# Builds PROJ as static libraries, with its database (proj.db) embedded, for
# one target, from pinned source releases checked by SHA-256.
#
#   sh src/nimProjStatic/native/build.sh [TARGET] [OUTDIR]
#
# (In a package Nimble installed, the same file is nimProjStatic/native/build.sh
# under the package's directory.)
#
# TARGET   linux-x86_64 or linux-aarch64 (built with the host's C/C++ compiler,
#          default: the host), or windows-x86_64 (cross-built with zig).
# OUTDIR   where lib/ and include/ go (default: build/TARGET beside this
#          package's .nimble file, which is where the Nim code looks; elsewhere,
#          compile with -d:nimProjStaticDir=OUTDIR).
#
# Needs: sh, curl (or wget), sha256sum (or shasum), cmake >= 3.16, a C and C++17
# compiler (cc and c++, or $CC and $CXX), and for windows-x86_64 zig. Ninja is
# used when present. Downloads go to build/downloads and are reused.
#
# Environment: JOBS (parallel jobs, default: all cores), KEEP_WORK=1 (keep the
# intermediate build trees, about 0.5 to 1 GB per target).
set -eu

# ----------------------------------------------------------------- pins --
PROJ_VERSION=9.9.0
PROJ_URLS="https://github.com/OSGeo/PROJ/releases/download/$PROJ_VERSION/proj-$PROJ_VERSION.tar.gz https://download.osgeo.org/proj/proj-$PROJ_VERSION.tar.gz"
PROJ_SHA256=791a0610547eeabb17006cfd49cdbd2034f3240f47ed5e88a1031811f4e2bcf3

SQLITE_VERSION=3.54.1
SQLITE_ID=3540100
SQLITE_URLS="https://www.sqlite.org/2026/sqlite-amalgamation-$SQLITE_ID.zip"
SQLITE_SHA256=0a9c8e34352dad46006aa82836d5383bff9dc6bc9ce5a60553c05aa30e6ad1f9

ZLIB_VERSION=1.3.1
ZLIB_URLS="https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/zlib-$ZLIB_VERSION.tar.gz https://zlib.net/fossils/zlib-$ZLIB_VERSION.tar.gz"
ZLIB_SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23

TIFF_VERSION=4.7.1
TIFF_URLS="https://download.osgeo.org/libtiff/tiff-$TIFF_VERSION.tar.gz"
TIFF_SHA256=f698d94f3103da8ca7438d84e0344e453fe0ba3b7486e04c5bf7a9a3fabe9b69

# ---------------------------------------------------------------- setup --
here=$(cd "$(dirname "$0")" && pwd)
# The package root holds nimProjStatic.nimble: two levels up where Nimble
# installed the package (it keeps only src/), three in the repository.
pkg=$(cd "$here/../.." && pwd)
if [ ! -f "$pkg/nimProjStatic.nimble" ]; then
  pkg=$(cd "$here/../../.." && pwd)
fi
if [ ! -f "$pkg/nimProjStatic.nimble" ]; then
  echo "error: nimProjStatic.nimble not found above $here" >&2; exit 1
fi

host_arch=$(uname -m)
case $host_arch in
  x86_64|amd64) host_arch=x86_64 ;;
  aarch64|arm64) host_arch=aarch64 ;;
esac
target=${1:-linux-$host_arch}
case $target in
  linux-x86_64|linux-aarch64)
    if [ "$target" != "linux-$host_arch" ]; then
      echo "error: $target can only be built on a $target host" >&2; exit 2
    fi ;;
  windows-x86_64) ;;
  *) echo "error: unknown target '$target' (linux-x86_64, linux-aarch64, windows-x86_64)" >&2
     exit 2 ;;
esac

out=${2:-$pkg/build/$target}
mkdir -p "$out"
out=$(cd "$out" && pwd)
dl=$pkg/build/downloads
srcroot=$pkg/build/src
work=$out/work
mkdir -p "$dl" "$srcroot" "$work"

if [ -z "${JOBS:-}" ]; then
  JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
fi

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "error: '$1' not found: $2" >&2; exit 1; }
}
need cmake "install CMake 3.16 or newer"
if [ "$target" = windows-x86_64 ]; then
  need zig "the Windows target is cross-built with zig (https://ziglang.org)"
fi
CC=${CC:-cc}
CXX=${CXX:-c++}
need "$CC" "set CC to a C compiler"
need "$CXX" "set CXX to a C++17 compiler"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

fetch() { # fetch <file name> <sha256> <urls...>: into $dl, verified
  name=$1; want=$2; shift 2
  f=$dl/$name
  if [ -f "$f" ] && [ "$(sha256 "$f")" = "$want" ]; then
    return 0
  fi
  for url in "$@"; do
    echo "== download $url"
    rm -f "$f.part"
    if command -v curl >/dev/null 2>&1; then
      curl -fL --retry 5 --retry-delay 3 --connect-timeout 30 -o "$f.part" "$url" || continue
    else
      wget -t 5 -O "$f.part" "$url" || continue
    fi
    got=$(sha256 "$f.part")
    if [ "$got" = "$want" ]; then
      mv "$f.part" "$f"
      return 0
    fi
    echo "warning: $url: SHA-256 $got, expected $want; not used" >&2
  done
  rm -f "$f.part"
  echo "error: could not download $name with SHA-256 $want" >&2
  exit 1
}

unpack() { # unpack <archive> <directory it creates>
  if [ ! -d "$srcroot/$2" ]; then
    echo "== unpack $1"
    (cd "$srcroot" && cmake -E tar xf "$dl/$1")
  fi
}

fetch "proj-$PROJ_VERSION.tar.gz" "$PROJ_SHA256" $PROJ_URLS
fetch "sqlite-amalgamation-$SQLITE_ID.zip" "$SQLITE_SHA256" $SQLITE_URLS
fetch "zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256" $ZLIB_URLS
fetch "tiff-$TIFF_VERSION.tar.gz" "$TIFF_SHA256" $TIFF_URLS
unpack "proj-$PROJ_VERSION.tar.gz" "proj-$PROJ_VERSION"
unpack "sqlite-amalgamation-$SQLITE_ID.zip" "sqlite-amalgamation-$SQLITE_ID"
unpack "zlib-$ZLIB_VERSION.tar.gz" "zlib-$ZLIB_VERSION"
unpack "tiff-$TIFF_VERSION.tar.gz" "tiff-$TIFF_VERSION"
proj_src=$srcroot/proj-$PROJ_VERSION
sqlite_src=$srcroot/sqlite-amalgamation-$SQLITE_ID
zlib_src=$srcroot/zlib-$ZLIB_VERSION
tiff_src=$srcroot/tiff-$TIFF_VERSION

# The C compiler and archiver for the target, and CMake's cross settings.
if [ "$target" = windows-x86_64 ]; then
  zt=x86_64-windows-gnu
  mkdir -p "$work/bin"
  for tool in cc c++ ar ranlib rc; do
    printf '#!/bin/sh\nexec zig %s "$@"\n' "$tool" > "$work/bin/zig-$tool"
    chmod +x "$work/bin/zig-$tool"
  done
  tcc="$work/bin/zig-cc -target $zt"
  tar_="$work/bin/zig-ar"
  cat > "$work/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER "$work/bin/zig-cc")
set(CMAKE_C_COMPILER_TARGET $zt)
set(CMAKE_CXX_COMPILER "$work/bin/zig-c++")
set(CMAKE_CXX_COMPILER_TARGET $zt)
set(CMAKE_AR "$work/bin/zig-ar")
set(CMAKE_RANLIB "$work/bin/zig-ranlib")
set(CMAKE_RC_COMPILER "$work/bin/zig-rc")
EOF
  cross="-DCMAKE_TOOLCHAIN_FILE=$work/toolchain.cmake"
  pic=""
else
  tcc="$CC"
  tar_="ar"
  cross="-DCMAKE_C_COMPILER=$CC -DCMAKE_CXX_COMPILER=$CXX"
  pic="-fPIC"
fi

gen=""
if command -v ninja >/dev/null 2>&1; then
  gen="-G Ninja"
fi

start=$(date +%s)
mkdir -p "$out/lib" "$out/include"

# --------------------------------------------------------------- sqlite --
# One static SQLite for PROJ, from the amalgamation. PROJ's build also needs a
# sqlite3 program running on the build machine, to turn its SQL into proj.db.
sqlite_flags="-O2 -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_RTREE"
echo "== sqlite $SQLITE_VERSION"
mkdir -p "$work/sqlite"
# shellcheck disable=SC2086
$tcc $sqlite_flags $pic -c "$sqlite_src/sqlite3.c" -o "$work/sqlite/sqlite3.o"
rm -f "$out/lib/libsqlite3.a"
$tar_ rcs "$out/lib/libsqlite3.a" "$work/sqlite/sqlite3.o"
cp "$sqlite_src/sqlite3.h" "$sqlite_src/sqlite3ext.h" "$out/include/"
host_sqlite=$pkg/build/host/sqlite3-$SQLITE_VERSION
if [ ! -x "$host_sqlite" ]; then
  mkdir -p "$pkg/build/host"
  "$CC" -O2 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_THREADSAFE=0 -DHAVE_READLINE=0 \
    "$sqlite_src/shell.c" "$sqlite_src/sqlite3.c" -o "$host_sqlite.part" -lm
  mv "$host_sqlite.part" "$host_sqlite"
fi

# ----------------------------------------------------------------- zlib --
# Compiled file by file: zlib's own CMake build fails under zig's resource
# compiler, and its 15 sources need no configuration.
echo "== zlib $ZLIB_VERSION"
mkdir -p "$work/zlib"
zlib_flags=""
if [ "$target" != windows-x86_64 ]; then
  zlib_flags="-DHAVE_UNISTD_H" # read, write, lseek, close (Windows: io.h)
fi
for c in adler32 compress crc32 deflate gzclose gzlib gzread gzwrite infback \
    inffast inflate inftrees trees uncompr zutil; do
  # shellcheck disable=SC2086
  $tcc -O2 $pic $zlib_flags -I"$zlib_src" -c "$zlib_src/$c.c" -o "$work/zlib/$c.o"
done
rm -f "$out/lib/libz.a"
$tar_ rcs "$out/lib/libz.a" "$work/zlib"/*.o
cp "$zlib_src/zlib.h" "$zlib_src/zconf.h" "$out/include/"

# ----------------------------------------------------------------- tiff --
# libtiff with the zlib (deflate) codec only: what PROJ's GeoTIFF grids use.
echo "== libtiff $TIFF_VERSION"
# shellcheck disable=SC2086
cmake -S "$tiff_src" -B "$work/tiff" $gen $cross -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$work/tiffinst" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF \
  -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF \
  -Dtiff-deprecated=OFF -Dcxx=OFF \
  -Dzlib=ON -DZLIB_INCLUDE_DIR="$out/include" -DZLIB_LIBRARY="$out/lib/libz.a" \
  -Djpeg=OFF -Dold-jpeg=OFF -Djbig=OFF -Dlzma=OFF -Dzstd=OFF -Dwebp=OFF \
  -Dlerc=OFF -Dlibdeflate=OFF -Dpixarlog=OFF
cmake --build "$work/tiff" --parallel "$JOBS"
cmake --install "$work/tiff"
cp "$work/tiffinst/lib/libtiff.a" "$out/lib/"

# ----------------------------------------------------------------- PROJ --
# EMBED_RESOURCE_FILES puts proj.db (and PROJ's small init files) inside the
# library. USE_ONLY_EMBEDDED_RESOURCE_FILES stays OFF, or PROJ could open no
# grid file from disk at all; the Nim code points every context at the embedded
# database explicitly, so a proj.db elsewhere on the machine is never read.
# EMBED_PROJ_DATA_PATH=OFF: no build-machine path is baked in. No network code.
echo "== PROJ $PROJ_VERSION"
# shellcheck disable=SC2086
cmake -S "$proj_src" -B "$work/proj" $gen $cross -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$work/projinst" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF \
  -DEMBED_RESOURCE_FILES=ON -DUSE_ONLY_EMBEDDED_RESOURCE_FILES=OFF \
  -DEMBED_PROJ_DATA_PATH=OFF \
  -DENABLE_CURL=OFF -DENABLE_TIFF=ON -DBUILD_APPS=OFF -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DTIFF_INCLUDE_DIR="$work/tiffinst/include" -DTIFF_LIBRARY="$out/lib/libtiff.a" \
  -DEXE_SQLITE3="$host_sqlite" -DSQLite3_INCLUDE_DIR="$out/include" \
  -DSQLite3_LIBRARY="$out/lib/libsqlite3.a"
cmake --build "$work/proj" --parallel "$JOBS"
cmake --install "$work/proj"
cp "$work/projinst/lib/libproj.a" "$out/lib/"
cp "$work/projinst/include/proj.h" "$work/projinst/include/proj_experimental.h" \
  "$work/projinst/include/proj_constants.h" "$out/include/"

# ---------------------------------------------------------------- stamp --
# The Nim code reads this at compile time and refuses a build of another PROJ.
cat > "$out/BUILD-INFO" <<EOF
target=$target
proj=$PROJ_VERSION
sqlite=$SQLITE_VERSION
zlib=$ZLIB_VERSION
libtiff=$TIFF_VERSION
EOF

if [ "${KEEP_WORK:-0}" != 1 ]; then
  rm -rf "$work"
fi
echo "== done: $target in $(( $(date +%s) - start )) s -> $out"
