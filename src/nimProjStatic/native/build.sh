#!/bin/sh
# Builds PROJ as static libraries, with its database (proj.db) embedded, for
# one target, from a finished archive or the pinned sources, checked by SHA-256.
#
#   sh build.sh [--where | --download | --stamp] [--quiet] [--from-source] [TARGET] [OUTDIR]
#
# The Nim code runs this by itself during compilation when the libraries for
# the target are missing; running it by hand (or `nim buildNative`) does the
# same thing in the foreground.
#
# TARGET   linux-x86_64 or linux-aarch64 (built on the matching Linux host),
#          macos-aarch64 or macos-x86_64 (built on macOS, for macOS 11.0 or newer),
#          or windows-x86_64 (cross-built with zig). Default: the host.
# OUTDIR   where lib/ and include/ go. Default: build/TARGET beside this
#          package's .nimble file, or, when that place cannot be written (a
#          read-only package folder), $XDG_CACHE_HOME/nimProjStatic/VERSION/TARGET
#          (default ~/.cache/...). Downloads and sources go in the same build/
#          (or cache) folder. NIMPROJSTATIC_BUILD_ROOT=DIR chooses that folder.
#
# --where  Build nothing: print "nimProjStatic-dir: DIR",
#          "nimProjStatic-state: complete|missing", "nimProjStatic-log: LOG",
#          and "nimProjStatic-archive: NAME" or "nimProjStatic-archive: none (WHY)".
# --download  Only download the pinned sources into the build folder's
#          downloads/ and check them (to build later without the network).
# --stamp  Print the BUILD-INFO a finished build of this recipe has, for any
#          TARGET on any computer.
# --quiet  Write the build's output to build-TARGET.log in the build folder and
#          print only its last lines, on failure.
# --from-source  Use the pinned sources, even if a finished archive is available
#                or the output folder already holds an installed one.
#
# The build is finished when OUTDIR has the required libraries and headers and
# the current BUILD-INFO. The stamp is written last.
# Two locks (directories) keep two builds out of the same folders: build.lock in
# the build folder, then OUTDIR.build.lock beside OUTDIR. The second build waits,
# then finds the first one's result.
#
# Needs: sh, curl or wget, sha256sum (or shasum). Finished archives require tar
# and gzip, and on Linux, glibc at least 2.28. A source build needs cmake >= 3.22.1,
# a C and C++17 compiler (cc and c++, or $CC and $CXX), and for windows-x86_64
# zig and LLVM's llvm-objcopy and llvm-nm (or llvm-objcopy-14 and llvm-nm-14).
# On macOS, install CMake with `brew install cmake`. Ninja is used when present.
#
# Environment: JOBS (parallel jobs, default: all cores), KEEP_WORK=1 (keep the
# intermediate build trees, about 0.5 to 1 GB per target),
# NIMPROJSTATIC_MIRROR=URL (a folder or URL prefix holding the archives by
# their file names, tried first; still checked by SHA-256).
set -eu
exec 3>&1 # the real stdout, for the result lines when --quiet redirects the rest

# ----------------------------------------------------------------- pins --
# Bump RECIPE when the way things are built changes (flags, options),
# or a pin changes, so that libraries built the old way are rebuilt.
RECIPE=9

PROJ_VERSION=9.9.1
PROJ_URLS="https://github.com/OSGeo/PROJ/releases/download/$PROJ_VERSION/proj-$PROJ_VERSION.tar.gz https://download.osgeo.org/proj/proj-$PROJ_VERSION.tar.gz"
PROJ_SHA256=26b62002f5ab5c8b0ea77172b7dcff32e01a69b080e473f3a3b8bf2de5e23fc6

SQLITE_VERSION=3.55.0
SQLITE_ID=3550000
SQLITE_URLS="https://www.sqlite.org/2026/sqlite-amalgamation-$SQLITE_ID.zip https://www2.sqlite.org/2026/sqlite-amalgamation-$SQLITE_ID.zip https://www3.sqlite.org/2026/sqlite-amalgamation-$SQLITE_ID.zip"
SQLITE_SHA256=c3408626159420e3096ff78825648787eb92e3e1250ecbae1ea096cfeb1fd782

ZLIB_VERSION=1.4
ZLIB_URLS="https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/zlib-$ZLIB_VERSION.tar.gz https://zlib.net/zlib-$ZLIB_VERSION.tar.gz https://zlib.net/fossils/zlib-$ZLIB_VERSION.tar.gz"
ZLIB_SHA256=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584

TIFF_VERSION=4.7.2
# libtiff has one official download site (its GitLab releases link to it).
TIFF_URLS="https://download.osgeo.org/libtiff/tiff-$TIFF_VERSION.tar.gz"
TIFF_SHA256=672bd7d10aee4606171afb864f3570b83340f6a33e2c186dc0512f7145ffdf6a

# Published archives are immutable. Add checksums only after the files are uploaded.
GLIBC_MIN=28 # glibc 2.x baseline of the Linux image in native.yml
prebuilt_sha256() {
  case $PROJ_VERSION-r$RECIPE-$target in
  esac
}

# ------------------------------------------------------------ arguments --
mode=build
quiet=0
from_source=0
while [ $# -gt 0 ]; do
  case $1 in
    --where) mode=where ;;
    --download) mode=download ;;
    --stamp) mode=stamp ;;
    --quiet) quiet=1 ;;
    --from-source) from_source=1 ;;
    --) shift; break ;;
    -*) echo "error: unknown option '$1'" >&2; exit 2 ;;
    *) break ;;
  esac
  shift
done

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

host_os=$(uname -s)
host_arch=$(uname -m)
case $host_arch in
  x86_64|amd64) host_arch=x86_64 ;;
  aarch64|arm64) host_arch=aarch64 ;;
esac
host_target=linux-$host_arch
if [ "$host_os" = Darwin ]; then host_target=macos-$host_arch; fi
target=${1:-$host_target}
mac_arch=
case $target in
  linux-x86_64|linux-aarch64)
    # --stamp builds nothing: it answers on every computer.
    if [ "$mode" != stamp ] &&
        { [ "$host_os" != Linux ] || [ "$target" != "linux-$host_arch" ]; }; then
      echo "error: $target can only be built on a $target host (this one: $host_os $host_arch)" >&2
      exit 2
    fi ;;
  macos-aarch64|macos-x86_64)
    if [ "$mode" != stamp ] && [ "$host_os" != Darwin ]; then
      echo "error: $target can only be built on macOS (this one: $host_os $host_arch)" >&2
      exit 2
    fi
    case $target in
      macos-aarch64) mac_arch=arm64 ;;
      macos-x86_64) mac_arch=x86_64 ;;
    esac ;;
  windows-x86_64) ;;
  *) echo "error: unknown target '$target' (linux-x86_64, linux-aarch64, macos-aarch64, macos-x86_64, windows-x86_64)" >&2
     exit 2 ;;
esac

stamp_text() { # what BUILD-INFO says of a finished build
  cat <<EOF
target=$target
recipe=$RECIPE
proj=$PROJ_VERSION
proj-sha256=$PROJ_SHA256
sqlite=$SQLITE_VERSION
sqlite-sha256=$SQLITE_SHA256
zlib=$ZLIB_VERSION
zlib-sha256=$ZLIB_SHA256
libtiff=$TIFF_VERSION
libtiff-sha256=$TIFF_SHA256
complete=yes
EOF
}

complete_in() { # complete_in <dir>: the stamp and required libraries and headers
  [ -f "$1/BUILD-INFO" ] && [ "$(cat "$1/BUILD-INFO")" = "$(stamp_text)" ] &&
    [ -f "$1/lib/libproj.a" ] && [ -f "$1/lib/libtiff.a" ] &&
    [ -f "$1/lib/libz.a" ] && [ -f "$1/lib/libsqlite3.a" ] &&
    [ -f "$1/include/proj.h" ] && [ -f "$1/include/geodesic.h" ]
}

complete() { # use OUTDIR by default, or check the package build/ while choosing it
  complete_in "${1:-$out}" &&
    { [ "$from_source" = 0 ] || [ ! -e "${1:-$out}/PREBUILT" ]; }
}

# Where things go: the package's build/ if it holds a complete build (even
# read-only) or can be written, else a cache.
can_write() { # can_write <path>: the path, or its nearest existing parent, is writable
  d=$1
  while [ ! -d "$d" ]; do d=$(dirname "$d"); done
  [ -w "$d" ]
}
if [ -n "${NIMPROJSTATIC_BUILD_ROOT:-}" ]; then
  root=$NIMPROJSTATIC_BUILD_ROOT
elif [ -z "${2:-}" ] && complete "$pkg/build/$target"; then
  root=$pkg/build
elif can_write "$pkg/build"; then
  root=$pkg/build
else
  cache=${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}
  root=$cache/nimProjStatic/$PROJ_VERSION
fi
mkdir -p "$root" 2>/dev/null || true
if [ -d "$root" ]; then root=$(cd "$root" && pwd); else case $root in /*) ;; *) root=$PWD/$root ;; esac; fi
out=${2:-$root/$target}
case $out in /*) ;; *) out=$PWD/$out ;; esac
log=$root/build-$target.log

if [ "$mode" = stamp ]; then
  stamp_text
  exit 0
fi

glibc_compatible() {
  libc=$(getconf GNU_LIBC_VERSION 2>/dev/null) || return 1
  case $libc in 'glibc 2.'*) minor=${libc#glibc 2.} ;; *) return 1 ;; esac
  case $minor in ''|*[!0-9]*) return 1 ;; esac
  [ "$minor" -ge "$GLIBC_MIN" ] 2>/dev/null
}

archive=nimProjStatic-native-$PROJ_VERSION-r$RECIPE-$target.tar.gz
prebuilt_sum=$(prebuilt_sha256)
nofetch=
if [ "$from_source" = 1 ]; then
  nofetch="--from-source requested"
elif [ -z "$prebuilt_sum" ]; then
  nofetch="no archive for recipe $RECIPE"
elif ! command -v tar >/dev/null 2>&1 || ! command -v gzip >/dev/null 2>&1; then
  nofetch="needs tar and gzip"
elif [ "${target#linux-}" != "$target" ] && ! glibc_compatible; then
  nofetch="needs glibc 2.$GLIBC_MIN or newer"
fi

report() {
  echo "nimProjStatic-dir: $out" >&3
  if complete; then echo "nimProjStatic-state: complete" >&3
  else echo "nimProjStatic-state: missing" >&3; fi
}

if [ "$mode" = where ]; then
  report
  echo "nimProjStatic-log: $log" >&3
  if [ -n "$nofetch" ]; then echo "nimProjStatic-archive: none ($nofetch)" >&3
  else echo "nimProjStatic-archive: $archive" >&3; fi
  exit 0
fi
if [ "$mode" = build ] && complete; then
  echo "== $target is up to date in $out"
  report
  exit 0
fi

# ---------------------------------------------------------------- tools --
need() {
  command -v "$1" >/dev/null 2>&1 || { echo "error: '$1' not found: $2" >&2; exit 1; }
}
need_download_tool() {
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    echo "error: neither curl nor wget found: install one" >&2; exit 1
  fi
}
need_build_tools() {
  cmake_help="install CMake 3.22.1 or newer${1:+ ($1)}"
  if [ -n "$mac_arch" ]; then cmake_help="$cmake_help (brew install cmake)"; fi
  need cmake "$cmake_help"
  need_download_tool
  if [ "$target" = windows-x86_64 ]; then
    need zig "the Windows target is cross-built with zig (https://ziglang.org)"
    llvm_objcopy=$(command -v llvm-objcopy || command -v llvm-objcopy-14) ||
      need llvm-objcopy "install LLVM tools to prepare the Windows PROJ archive"
    llvm_nm=$(command -v llvm-nm || command -v llvm-nm-14) ||
      need llvm-nm "install LLVM tools to prepare the Windows PROJ archive"
  fi
  CC=${CC:-cc}
  CXX=${CXX:-c++}
  need "$CC" "install a C compiler or set CC"
  need "$CXX" "install a C++17 compiler or set CXX"
}
if [ "$mode" = build ] && [ -n "$nofetch" ]; then
  need_build_tools "${prebuilt_sum:+$nofetch}"
else
  need_download_tool
fi
case $root$out in
  *\'*) echo "error: the build folders must not contain a single quote: $root $out" >&2
        exit 1 ;;
esac

# ----------------------------------------------------------------- lock --
cannot_write() { # cannot_write <folder> <why>
  echo "error: cannot write in the folder $1: $2" >&2
  exit 1
}
why=$(mkdir -p "$root" 2>&1) || cannot_write "$root" "$why"
lock=$root/build.lock
holding=0 # 1: $lock, 2: $outlock too
reaping= # the LOCK.reap this build holds
logging=0
finish() {
  rc=$?
  if [ -n "$reaping" ]; then rm -rf "$reaping"; fi
  if [ "$holding" -ge 2 ]; then rm -rf "$outlock"; fi
  if [ "$holding" -ge 1 ]; then rm -rf "$lock"; fi
  if [ "$rc" -ne 0 ] && [ "$logging" = 1 ]; then
    echo "== the build of $target failed; the end of $log:" >&3
    tail -n 40 "$log" >&3
  fi
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

# A lock is a directory (mkdir is atomic) holding "owner": the pid and the
# start time of the build that holds it (the start time tells a pid that was
# reused). A waiter that finds the owner gone removes the lock only while it
# holds LOCK.reap, and after reading the owner again: two waiters never remove
# each other's new lock.
start_of() { # start_of <pid>: when the process started; "" when it is gone
  if [ -r "/proc/$1/stat" ]; then
    sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f20
  else
    LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' '_'
  fi
}
alive() { # alive "<pid> <start>": that process still runs
  ap=${1%% *}
  [ -n "$ap" ] && kill -0 "$ap" 2>/dev/null && [ "$(start_of "$ap")" = "${1#* }" ]
}
stale() { # stale <lock>: its owner is gone, or never wrote and that was long ago
  so=$(cat "$1/owner" 2>/dev/null || true)
  if [ -n "$so" ]; then
    ! alive "$so"
  else
    [ -d "$1" ] && [ -n "$(find "$1" -maxdepth 0 -mmin +2 2>/dev/null)" ]
  fi
}
me="$$ $(start_of $$)"

take() { # take <lock> <folder>: hold the lock of that folder, once no other build does
  waited=0
  while ! mkdir "$1" 2>/dev/null; do
    # No other build to wait for: stop when no lock can be made here at all. The
    # name of its own tells that from a lock given up since the mkdir above.
    if { [ ! -e "$1" ] || stale "$1"; } &&
        ! why=$(mkdir "$1.$$" 2>&1 && rmdir "$1.$$" 2>&1); then
      cannot_write "$(dirname "$1")" "$why"
    fi
    if stale "$1" && mkdir "$1.reap" 2>/dev/null; then
      reaping=$1.reap
      echo "$me" > "$1.reap/owner"
      if stale "$1"; then # still, now that no other waiter can act
        echo "== removing the lock of a build that is gone ($(cat "$1/owner" 2>/dev/null || echo 'no owner'))"
        rm -rf "$1"
      fi
      reaping= # first: once it is removed, another waiter may hold one of that name
      rm -rf "$1.reap"
      continue
    fi
    if [ -d "$1.reap" ] && stale "$1.reap"; then
      rm -rf "$1.reap"
    fi
    if [ "$waited" = 0 ]; then
      echo "== another build is running in $2 ($(cat "$1/owner" 2>/dev/null || echo 'starting')); waiting"
    fi
    waited=$((waited + 2))
    if [ "$waited" -gt 3600 ]; then
      echo "error: waited an hour for the build lock $1; remove it if no build is running" >&2
      exit 1
    fi
    sleep 2
    if [ "$mode" = build ] && complete; then # the other build produced it
      report
      exit 0
    fi
  done
  holding=$((holding + 1))
  echo "$me" > "$1/owner" ||
    cannot_write "$(dirname "$1")" "no owner in the lock $1"
}

# Always the build folder's lock first, then OUTDIR's: two builds never wait for
# each other. OUTDIR's is taken for the default one too, which another package
# may name as its OUTDIR.
take "$lock" "$root"
if [ "$mode" = build ]; then
  why=$(mkdir -p "$out" 2>&1) || cannot_write "$out" "$why"
  real=$(cd "$out" && pwd -P) # one lock, however OUTDIR is written
  outlock=$real.build.lock    # never the name of a build folder's own lock
  # A folder given to this user inside one that is not: the lock goes in it.
  [ -w "$(dirname "$real")" ] || outlock=$real/.build.lock
  take "$outlock" "$out"
  if complete; then # finished by another build meanwhile
    report
    exit 0
  fi
  [ -w "$out" ] || cannot_write "$out" "no permission"
fi

if [ "$quiet" = 1 ]; then
  exec >"$log" 2>&1
  logging=1
fi

dl=$root/downloads
mkdir -p "$dl"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# curl's options: retry on every error where it can (curl 7.71 and newer),
# and give up on a transfer that stalls (under 1 kB/s for a minute) so that the
# next URL is tried.
curl_opts="-fL --retry 5 --retry-delay 3 --connect-timeout 30 --speed-limit 1024 --speed-time 60"
if command -v curl >/dev/null 2>&1; then
  curl_version=$(curl --version 2>/dev/null | sed -n '1s/^curl \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')
  if [ -n "$curl_version" ]; then
    curl_major=${curl_version% *}
    curl_minor=${curl_version#* }
    if [ "$curl_major" -gt 7 ] || { [ "$curl_major" -eq 7 ] && [ "$curl_minor" -ge 71 ]; }; then
      curl_opts="$curl_opts --retry-all-errors"
    fi
  fi
fi

download() { # download <url> <file>: with curl, else wget
  if command -v curl >/dev/null 2>&1; then
    # shellcheck disable=SC2086
    curl $curl_opts -o "$2" "$1"
  else
    wget --tries=5 --waitretry=3 --timeout=60 -O "$2" "$1"
  fi
}

receive() { # receive <url or path> <file>
  case $1 in
    http://*|https://*) download "$1" "$2" ;;
    file://*) cp "${1#file://}" "$2" 2>/dev/null ;;
    *) cp "$1" "$2" 2>/dev/null ;;
  esac
}

fetch() { # fetch <file name> <sha256> <urls...>: into $dl, verified
  name=$1; want=$2; shift 2
  f=$dl/$name
  if [ -f "$f" ] && [ "$(sha256 "$f")" = "$want" ]; then
    return 0
  fi
  if [ -n "${NIMPROJSTATIC_MIRROR:-}" ]; then
    set -- "${NIMPROJSTATIC_MIRROR%/}/$name" "$@"
  fi
  for url in "$@"; do
    echo "== download $url"
    rm -f "$f.part"
    receive "$url" "$f.part" || continue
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

fetch_prebuilt() {
  file=$dl/$archive
  if [ -f "$file" ] && [ "$(sha256 "$file")" = "$prebuilt_sum" ]; then
    return 0
  fi
  set -- "https://github.com/xrfez/nimProjStatic/releases/download/native/$archive"
  if [ -n "${NIMPROJSTATIC_MIRROR:-}" ]; then
    set -- "${NIMPROJSTATIC_MIRROR%/}/$archive" "$@"
  fi
  for url in "$@"; do
    echo "== download $url"
    rm -f "$file.part" || exit 1
    receive "$url" "$file.part" || continue
    got=$(sha256 "$file.part")
    if [ "$got" = "$prebuilt_sum" ]; then
      mv "$file.part" "$file" || exit 1
      return 0
    fi
    rm -f "$file.part"
    echo "error: $url: SHA-256 $got, expected $prebuilt_sum; nothing was installed. Use --from-source (-d:nimProjStaticFromSource in Nim)." >&2
    exit 1
  done
  rm -f "$file.part"
  return 1
}

install_prebuilt() {
  stage=$out/prebuilt.part
  staged=$stage/$target
  rm -f "$out/BUILD-INFO" "$out/PREBUILT"
  if [ -d "$stage" ]; then rm -r "$stage"; fi
  mkdir "$stage"
  if ! tar -xzf "$dl/$archive" -C "$stage" || ! complete_in "$staged" ||
      [ ! -f "$staged/LICENSE" ] || [ ! -f "$staged/THIRD-PARTY.md" ]; then
    echo "error: $archive does not hold a complete build for this stamp; nothing was installed." >&2
    exit 1
  fi
  mkdir -p "$out/lib" "$out/include"
  mv -f "$staged"/lib/* "$out/lib/"
  mv -f "$staged"/include/* "$out/include/"
  mv -f "$staged/LICENSE" "$staged/THIRD-PARTY.md" "$out/"
  printf '%s %s\n' "$archive" "$prebuilt_sum" > "$out/PREBUILT"
  mv -f "$staged/BUILD-INFO" "$out/BUILD-INFO"
  rm -r "$stage"
  echo "== installed $archive in $out"
  report
}

unpack() { # unpack <archive> <want sha256> <directory it creates>
  # fetch has just verified the archive. A tree is reused only when it was
  # unpacked from an archive with this checksum, and completely (the marker
  # is written last); otherwise it is removed and unpacked again.
  marker=$srcroot/$3.unpacked
  if [ ! -d "$srcroot/$3" ] || [ "$(cat "$marker" 2>/dev/null || true)" != "$2" ]; then
    echo "== unpack $1"
    rm -rf "${srcroot:?}/$3" "$marker"
    (cd "$srcroot" && cmake -E tar xf "$dl/$1")
    echo "$2" > "$marker"
  fi
}

if [ "$mode" = build ] && [ -n "$prebuilt_sum" ]; then
  if [ -n "$nofetch" ]; then
    echo "== building from source ($nofetch)"
  elif fetch_prebuilt; then
    install_prebuilt
    exit 0
  else
    echo "== $archive could not be downloaded: building from source"
    need_build_tools "$archive could not be downloaded"
  fi
fi

fetch "proj-$PROJ_VERSION.tar.gz" "$PROJ_SHA256" $PROJ_URLS
fetch "sqlite-amalgamation-$SQLITE_ID.zip" "$SQLITE_SHA256" $SQLITE_URLS
fetch "zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256" $ZLIB_URLS
fetch "tiff-$TIFF_VERSION.tar.gz" "$TIFF_SHA256" $TIFF_URLS
if [ "$mode" = download ]; then
  echo "== the sources are in $dl"
  exit 0
fi

# From here on a build is running: no stamp until it is finished.
rm -f "$out/BUILD-INFO" "$out/PREBUILT"
if [ -z "${JOBS:-}" ]; then
  JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
fi
srcroot=$root/src
work=$out/work
mkdir -p "$out" "$srcroot" "$work" "$root/host"
unpack "proj-$PROJ_VERSION.tar.gz" "$PROJ_SHA256" "proj-$PROJ_VERSION"
unpack "sqlite-amalgamation-$SQLITE_ID.zip" "$SQLITE_SHA256" "sqlite-amalgamation-$SQLITE_ID"
unpack "zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256" "zlib-$ZLIB_VERSION"
unpack "tiff-$TIFF_VERSION.tar.gz" "$TIFF_SHA256" "tiff-$TIFF_VERSION"
proj_src=$srcroot/proj-$PROJ_VERSION
sqlite_src=$srcroot/sqlite-amalgamation-$SQLITE_ID
zlib_src=$srcroot/zlib-$ZLIB_VERSION
tiff_src=$srcroot/tiff-$TIFF_VERSION

# No build path in the libraries (__FILE__, assert, debug info).
outmap=0
case $out in "$root"/*) ;; *) outmap=1 ;; esac
cmake_pm="-g0 -ffile-prefix-map='$root'=. -fdebug-prefix-map='$root'=."
if [ "$outmap" = 1 ]; then
  cmake_pm="$cmake_pm -ffile-prefix-map='$out'=. -fdebug-prefix-map='$out'=."
fi

# The C compiler and archiver for the target, and CMake's cross settings.
sqlite_flags=
if [ "$target" = windows-x86_64 ]; then
  zt=x86_64-windows-gnu
  mkdir -p "$work/bin"
  # Zig adds the build or cache path to CodeView records even with -g0.
  # -s suppresses that path while keeping the COFF object symbols.
  for tool in cc c++ ar ranlib rc; do
    case $tool in
      cc|c++) printf '#!/bin/sh\nexec zig %s -target %s -s "$@"\n' "$tool" "$zt" ;;
      *) printf '#!/bin/sh\nexec zig %s "$@"\n' "$tool" ;;
    esac > "$work/bin/zig-$tool"
    chmod +x "$work/bin/zig-$tool"
  done
  tcc=$work/bin/zig-cc
  tar_=$work/bin/zig-ar
  archive_d=
  cat > "$work/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER "$work/bin/zig-cc")
set(CMAKE_CXX_COMPILER "$work/bin/zig-c++")
set(CMAKE_AR "$work/bin/zig-ar")
set(CMAKE_RANLIB "$work/bin/zig-ranlib")
set(CMAKE_RC_COMPILER "$work/bin/zig-rc")
EOF
  pic=""
else
  tcc=$CC
  tar_=ar
  # The deterministic default differs across GNU binutils builds.
  archive_d=D
  pic=-fPIC
  if [ -n "$mac_arch" ]; then
    export MACOSX_DEPLOYMENT_TARGET=11.0
    # Apple's ar has no D modifier. ZERO_AR_DATE zeroes archive timestamps.
    archive_d=
    export ZERO_AR_DATE=1
    sqlite_flags=-DSQLITE_ENABLE_LOCKING_STYLE=0
  fi
fi

# cc_ <args>: the target's C compiler, with the path maps.
cc_() {
  if [ -n "$mac_arch" ]; then set -- -arch "$mac_arch" "$@"; fi
  if [ "$outmap" = 1 ]; then
    "$tcc" -g0 "-ffile-prefix-map=$root=." "-fdebug-prefix-map=$root=." \
      "-ffile-prefix-map=$out=." "-fdebug-prefix-map=$out=." "$@"
  else
    "$tcc" -g0 "-ffile-prefix-map=$root=." "-fdebug-prefix-map=$root=." "$@"
  fi
}

# cmake_configure <source dir> <build dir> <options...>
cmake_configure() {
  csrc=$1; cbld=$2; shift 2
  if [ "$target" = windows-x86_64 ]; then
    set -- "-DCMAKE_TOOLCHAIN_FILE=$work/toolchain.cmake" "$@"
  else
    set -- "-DCMAKE_C_COMPILER=$CC" "-DCMAKE_CXX_COMPILER=$CXX" "$@"
    if [ -n "$archive_d" ]; then
      for lang in C CXX; do
        set -- "-DCMAKE_${lang}_ARCHIVE_CREATE=<CMAKE_AR> qc$archive_d <TARGET> <LINK_FLAGS> <OBJECTS>" \
          "-DCMAKE_${lang}_ARCHIVE_APPEND=<CMAKE_AR> q$archive_d <TARGET> <LINK_FLAGS> <OBJECTS>" \
          "-DCMAKE_${lang}_ARCHIVE_FINISH=<CMAKE_RANLIB> -$archive_d <TARGET>" "$@"
      done
    else
      set -- "-DCMAKE_OSX_ARCHITECTURES=$mac_arch" "$@"
    fi
  fi
  if command -v ninja >/dev/null 2>&1; then
    set -- -G Ninja "$@"
  fi
  cmake -S "$csrc" -B "$cbld" "-DCMAKE_C_FLAGS=$cmake_pm" "-DCMAKE_CXX_FLAGS=$cmake_pm" "$@"
}

start=$(date +%s)
mkdir -p "$out/lib" "$out/include"

# --------------------------------------------------------------- sqlite --
# One static SQLite for PROJ, from the amalgamation. PROJ's build also needs a
# sqlite3 program running on the build machine, to turn its SQL into proj.db.
echo "== sqlite $SQLITE_VERSION"
mkdir -p "$work/sqlite"
# SQLITE_TEMP_STORE=3: temporary tables and sorts stay in memory, so SQLite
# never looks for a temporary directory (/var/tmp, ...) or writes there.
# SQLITE_OMIT_RANDOMNESS: no /dev/urandom read; its seed only names temporary
# files (there are none) and feeds random(), which PROJ does not use.
cc_ -O2 -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_RTREE \
  -DSQLITE_TEMP_STORE=3 -DSQLITE_OMIT_RANDOMNESS $sqlite_flags \
  $pic -c "$sqlite_src/sqlite3.c" -o "$work/sqlite/sqlite3.o"
rm -f "$out/lib/libsqlite3.a"
"$tar_" "rcs$archive_d" "$out/lib/libsqlite3.a" "$work/sqlite/sqlite3.o"
cp "$sqlite_src/sqlite3.h" "$sqlite_src/sqlite3ext.h" "$out/include/"
host_sqlite=$root/host/sqlite3-$SQLITE_VERSION
if [ ! -x "$host_sqlite" ]; then
  "$CC" -O2 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_THREADSAFE=0 -DHAVE_READLINE=0 $sqlite_flags \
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
  zlib_flags="-fPIC -DHAVE_UNISTD_H" # read, write, lseek, close (Windows: io.h)
fi
for c in adler32 compress crc32 deflate gzclose gzlib gzread gzwrite infback \
    inffast inflate inftrees trees uncompr zutil; do
  # shellcheck disable=SC2086
  cc_ -O2 $zlib_flags "-I$zlib_src" -c "$zlib_src/$c.c" -o "$work/zlib/$c.o"
done
rm -f "$out/lib/libz.a"
"$tar_" "rcs$archive_d" "$out/lib/libz.a" "$work/zlib"/*.o
cp "$zlib_src/zlib.h" "$zlib_src/zconf.h" "$out/include/"

# ----------------------------------------------------------------- tiff --
# libtiff with the zlib (deflate) codec only: what PROJ's GeoTIFF grids use.
echo "== libtiff $TIFF_VERSION"
cmake_configure "$tiff_src" "$work/tiff" -DCMAKE_BUILD_TYPE=Release \
  "-DCMAKE_INSTALL_PREFIX=$work/tiffinst" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF \
  -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF \
  -Dtiff-deprecated=OFF -Dcxx=OFF \
  -Dzlib=ON "-DZLIB_INCLUDE_DIR=$out/include" "-DZLIB_LIBRARY=$out/lib/libz.a" \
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
# proj_resources overrides the global CMake PIC setting with its own option.
echo "== PROJ $PROJ_VERSION"
cmake_configure "$proj_src" "$work/proj" -DCMAKE_BUILD_TYPE=Release \
  "-DCMAKE_INSTALL_PREFIX=$work/projinst" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF \
  -DPROJ_OBJECT_LIBRARIES_POSITION_INDEPENDENT_CODE=ON \
  -DEMBED_RESOURCE_FILES=ON -DUSE_ONLY_EMBEDDED_RESOURCE_FILES=OFF \
  -DEMBED_PROJ_DATA_PATH=OFF \
  -DENABLE_CURL=OFF -DENABLE_TIFF=ON -DBUILD_APPS=OFF -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF \
  "-DTIFF_INCLUDE_DIR=$work/tiffinst/include" "-DTIFF_LIBRARY=$out/lib/libtiff.a" \
  "-DEXE_SQLITE3=$host_sqlite" "-DSQLite3_INCLUDE_DIR=$out/include" \
  "-DSQLite3_LIBRARY=$out/lib/libsqlite3.a"
cmake --build "$work/proj" --parallel "$JOBS"
cmake --install "$work/proj"
if [ "$target" = windows-x86_64 ]; then
  # Bundle only Zig's C++ runtime and the functions of windows-ucrt.cpp. GNU ld
  # cannot use the runtime's weak new/delete definitions or its linker
  # directives, and before 2.44 it breaks native thread-local storage, which only
  # cxa_exception_storage.obj has. Rename what is bundled and PROJ's references
  # together so that the program and its other C++ libraries use their own.
  (
    export LC_ALL=C
    coff=$(mktemp -d "$work/coff.XXXXXX")
    cd "$coff"
    printf 'int main() {}\n' > probe.cpp
    # Use relative cache paths because Zig prints the link arguments unquoted.
    export ZIG_GLOBAL_CACHE_DIR=cache ZIG_LOCAL_CACHE_DIR=local-cache
    if ! "$work/bin/zig-c++" -v probe.cpp -o probe.exe > link.log 2>&1; then
      cat link.log
      exit 1
    fi
    for runtime in c++ c++abi unwind; do
      archive=$(awk -v name="$runtime.lib" '
        /(^|[\/ ])lld-link / {
          for (i = 1; i <= NF; i++)
            if ($i ~ /^cache\// && substr($i, length($i) - length(name)) == "/" name)
              print $i
        }' link.log)
      if [ ! -f "$archive" ]; then
        echo "error: could not find Zig's $runtime.lib on its Windows C++ link line" >&2
        exit 1
      fi
      cp "$archive" "$runtime.lib"
    done

    mkdir objects
    index=0
    for archive in "$work/projinst/lib/libproj.a" "$PWD/c++.lib" "$PWD/c++abi.lib" "$PWD/unwind.lib"; do
      mkdir "${archive##*/}.members"
      cd "${archive##*/}.members"
      "$tar_" t "$archive" > paths
      sed 's|.*/||' paths > names
      "$tar_" x "$archive"
      # PROJ has archive members with the same basename in different source
      # directories. Extract each occurrence before giving it a unique name.
      awk '{name[NR] = $0; total[$0]++}
        END {for (i = 1; i <= NR; i++) print ++seen[name[i]], total[name[i]], name[i]}' \
        names > members
      while read -r occurrence total member; do
        case ${archive##*/}:$member in
          c++.lib:new.obj|c++abi.lib:stdlib_new_delete.obj) continue ;;
          c++abi.lib:cxa_exception_storage.obj) continue ;;
          # Nothing uses them, and they need the aligned operator new of a C++ runtime.
          c++.lib:memory_resource.obj|c++.lib:barrier.obj) continue ;;
        esac
        if [ "$total" -gt 1 ]; then "$tar_" xN "$occurrence" "$archive" "$member"; fi
        index=$((index + 1))
        cp "$member" "../objects/$(printf '%05d.obj' "$index")"
      done < members
      cd ..
    done
    for source in windows-new-delete.cpp windows-exception-globals.cpp windows-ucrt.cpp; do
      index=$((index + 1))
      "$work/bin/zig-c++" -std=c++20 -O2 -c "$here/$source" \
        -o "objects/$(printf '%05d.obj' "$index")"
    done
    "$llvm_nm" --defined-only --format=posix objects/*.obj > symbols
    awk '$1 ~ /^(\.refptr\.|\.weak\.)?(_Z|__cxa_|_Unwind_|__gxx_|unw_|__unw_|__libunwind_|__gcc_personality|_GCC_specific_handler|__clang_call_terminate|__abort_message|__dynamic_cast|mbsnrtowcs|wcsnrtombs|(sscanf|swprintf|strtold|wcstold)$)/ {
      print $1, "nps_" $1
    }' symbols > renames
    sort -u renames > symbol-map
    for object in objects/*.obj; do
      "$llvm_objcopy" --strip-debug --remove-section=.drectve --redefine-syms=symbol-map "$object"
    done
    "$tar_" rcs libproj.a objects/*.obj
    mv libproj.a "$out/lib/libproj.a"
  )
else
  cp "$work/projinst/lib/libproj.a" "$out/lib/"
fi
cp "$work/projinst/include/proj.h" "$work/projinst/include/proj_experimental.h" \
  "$work/projinst/include/proj_constants.h" "$work/projinst/include/geodesic.h" "$out/include/"

# ---------------------------------------------------------------- stamp --
# Written last, and renamed into place: the Nim code reads it at compile time
# and takes a folder without it for an unfinished build.
if [ "${KEEP_WORK:-0}" != 1 ]; then
  rm -rf "$work"
fi
stamp_text > "$out/BUILD-INFO.part"
mv "$out/BUILD-INFO.part" "$out/BUILD-INFO"
echo "== done: $target in $(( $(date +%s) - start )) s -> $out"
report
