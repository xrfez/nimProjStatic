#!/bin/sh
# Pack a finished build without compiling or downloading anything.
# Usage: pack.sh TARGET [OUTFILE]
set -eu
export LC_ALL=C

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || [ -z "$1" ]; then
  echo "usage: pack.sh TARGET [OUTFILE]" >&2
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
outfile=${2:-nimProjStatic-native-$version-r$recipe-$target.tar.gz}

# Stage only the files that belong in the archive, by name: anything else that lies in
# the build stays out. The temporary folder is beside the destination, so a failed tar or
# gzip leaves any previous archive intact. Files of a read-only build stay read-only in
# it: only -f removes them without asking at a terminal.
tmp=$(mktemp -d -- "$(dirname -- "$outfile")/.nimProjStatic-pack.XXXXXX")
trap 'rm -rf -- "$tmp"' 0
trap 'exit 1' HUP INT PIPE TERM
stage=$tmp/$target
mkdir -- "$stage" "$stage/include" "$stage/lib"
cp -- "$dir/BUILD-INFO" "$here/../LICENSE" "$here/../THIRD-PARTY.md" "$stage/"
for header in geodesic.h proj.h proj_constants.h proj_experimental.h \
    sqlite3.h sqlite3ext.h zconf.h zlib.h; do
  cp -- "$dir/include/$header" "$stage/include/"
done
for library in libproj.a libsqlite3.a libtiff.a libz.a; do
  cp -- "$dir/lib/$library" "$stage/lib/"
done

tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
  --mode='u=rwX,go=rX' -cf "$tmp/archive.tar" -C "$tmp" "$target"
gzip -n -c -- "$tmp/archive.tar" > "$tmp/archive.tar.gz"
mv -T -- "$tmp/archive.tar.gz" "$outfile"
sha256sum -- "$outfile"
printf 'size: %s bytes\n' "$(wc -c < "$outfile")"
