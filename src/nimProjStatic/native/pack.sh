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

# Stage only the distributable files. Keep the temporary archive beside its
# destination so a failed tar or gzip leaves any previous archive intact.
tmp=$(mktemp -d -- "$(dirname -- "$outfile")/.nimProjStatic-pack.XXXXXX")
trap 'rm -r -- "$tmp"' 0
trap 'exit 1' HUP INT TERM
mkdir -- "$tmp/$target"
cp -Rp -- "$dir/BUILD-INFO" "$dir/include" "$dir/lib" \
  "$here/../LICENSE" "$here/../THIRD-PARTY.md" "$tmp/$target/"

tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
  --mode='u=rwX,go=rX' -cf "$tmp/archive.tar" -C "$tmp" "$target"
gzip -n -c -- "$tmp/archive.tar" > "$tmp/archive.tar.gz"
mv -T -- "$tmp/archive.tar.gz" "$outfile"
sha256sum -- "$outfile"
printf 'size: %s bytes\n' "$(wc -c < "$outfile")"
