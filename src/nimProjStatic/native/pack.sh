#!/bin/sh
# Pack a finished build without compiling or downloading anything.
# Usage: pack.sh TARGET
set -eu
export LC_ALL=C

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: pack.sh TARGET" >&2
  exit 2
fi

here=$(cd "$(dirname -- "$0")" && pwd)
target=$1
where=$(sh "$here/build.sh" --where -- "$target")
dir=$(printf '%s\n' "$where" | sed -n 's/^nimProjStatic-dir: //p')
if ! printf '%s\n' "$where" | grep -qx 'nimProjStatic-state: complete'; then
  echo "error: $target build is incomplete in $dir" >&2
  exit 1
fi

version=$(sed -n 's/^proj=//p' "$dir/BUILD-INFO")
recipe=$(sed -n 's/^recipe=//p' "$dir/BUILD-INFO")
archive=nimProjStatic-native-$version-r$recipe-$target.tar

tar_tool=tar
if ! tar --version 2>/dev/null | grep -q 'GNU tar'; then
  tar_tool=gtar
  if ! gtar --version 2>/dev/null | grep -q 'GNU tar'; then
    echo "error: pack.sh needs GNU tar (install gtar on macOS: brew install gnu-tar)" >&2
    exit 1
  fi
fi

"$tar_tool" --format=gnu --mtime=@0 --owner=0 --group=0 --numeric-owner \
  --mode='ug-s,u=rwX,go=rX' --no-recursion --dereference --hard-dereference \
  --transform="s|^LICENSE$|$target/LICENSE|;s|^THIRD-PARTY\.md$|$target/THIRD-PARTY.md|" \
  -cf "$archive" -C "${dir%/*}" "$target" "$target/BUILD-INFO" \
  -C "$here/.." LICENSE THIRD-PARTY.md -C "${dir%/*}" \
  "$target/include" "$target/include/geodesic.h" "$target/include/proj.h" \
  "$target/include/proj_constants.h" "$target/include/proj_experimental.h" \
  "$target/include/sqlite3.h" "$target/include/sqlite3ext.h" \
  "$target/include/zconf.h" "$target/include/zlib.h" \
  "$target/lib" "$target/lib/libproj.a" "$target/lib/libsqlite3.a" \
  "$target/lib/libtiff.a" "$target/lib/libz.a"
gzip -nf -- "$archive"
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum -- "$archive.gz"
else
  shasum -a 256 -- "$archive.gz"
fi
printf 'size: %s bytes\n' "$(wc -c < "$archive.gz")"
