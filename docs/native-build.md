# The native build

`src/nimProjStatic/native/build.sh [--quiet] [--where | --download | --stamp] [TARGET] [OUTDIR]` builds four static libraries and
copies their headers:

| Library | Version | How |
|---|---|---|
| `libsqlite3.a` | SQLite 3.54.1 | the amalgamation, `-DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_RTREE -DSQLITE_TEMP_STORE=3 -DSQLITE_OMIT_RANDOMNESS` (temporary data in memory, so no temporary directory is looked for; no `/dev/urandom`, whose seed only names temporary files and feeds `random()`) |
| `libz.a` | zlib 1.3.1 | its 15 sources compiled directly (zlib's CMake fails under zig's resource compiler) |
| `libtiff.a` | libtiff 4.7.1 | CMake, the deflate codec only, no tools |
| `libproj.a` | PROJ 9.9.0 | CMake, see below |

Each archive is downloaded once into `build/downloads/` and must match the SHA-256 pinned in
the script; a mismatch is refused and the next URL tried. An unpacked source tree is reused
only when a marker, written after unpacking, holds the SHA-256 of the archive it came from
(otherwise it is removed and unpacked again). The script also compiles a `sqlite3` program
for the building machine (`build/host/`): PROJ's build uses it to turn its SQL files into
`proj.db`.

PROJ's CMake options:

- `EMBED_RESOURCE_FILES=ON`: `proj.db` and PROJ's small init files go inside the library.
- `USE_ONLY_EMBEDDED_RESOURCE_FILES=OFF`: ON would compile out all file access, and no grid
  file could be read. Instead, every context points PROJ at the embedded database
  explicitly and gives PROJ its own search path, so no file outside the grid directories is
  read (see `src/nimProjStatic/private/core.nim`).
- `EMBED_PROJ_DATA_PATH=OFF`: no path of the building machine is compiled in.
- `ENABLE_CURL=OFF`: no network code. `ENABLE_TIFF=ON`: GeoTIFF grids.
- `BUILD_SHARED_LIBS=OFF`, `CMAKE_POSITION_INDEPENDENT_CODE=ON`, no apps, tests or examples.
- `PROJ_OBJECT_LIBRARIES_POSITION_INDEPENDENT_CODE=ON`: PROJ sets PIC separately for the
  object that holds the embedded database so it can be linked into a PIE or shared library.

## When it runs

Compiling a program that imports `nimProjStatic` runs the script by itself when the
libraries for the target are missing, at compile time (`private/nativebuild.nim`, from
`private/abi.nim`). The target comes from the compile flags, not the machine: Linux
(x86-64 or aarch64, as `--cpu` says, on a machine of that kind), or Windows x86-64 with
`--os:windows` and zig (see [building for Windows](guide/windows.md)). The compiler prints one line saying what it builds
and where the log is (`build-<target>.log`); a failed build stops the compile with the end of
the log and what is missing.

- **Where.** `build/<target>/` beside `nimProjStatic.nimble` (a Nimble `pkgs2` folder, a
  `deps/` folder or this repository), also when that folder is read-only but holds a finished
  build. When it cannot be written and holds none, in
  `$XDG_CACHE_HOME/nimProjStatic/<PROJ version>/<target>/` (default `~/.cache/...`); the
  downloads and sources go in the same parent folder. `NIMPROJSTATIC_BUILD_ROOT=DIR`
  chooses that parent folder (in a compile an absolute path: a relative one is refused, also
  with `-d:nimProjStaticDir`; the script run by hand takes it from the current folder), and
  `-d:nimProjStaticDir=DIR` the output folder itself (an absolute path; built into when
  incomplete). With `-d:nimProjStaticDir` and a finished build
  there, the Nim code compares `BUILD-INFO` with the entire stamp for the compile target using
  the pins in the script, and checks the required files. A match needs no shell, including on
  Windows.
- **Finished or not.** `BUILD-INFO` is written last (to a temporary name, then renamed) and
  holds the target, the recipe number and the version and SHA-256 of every source. Those
  fields must match the current recipe and target, and the required files must be present.
  Changing a pinned version or checksum or the recipe number triggers a rebuild.
  A stamp converted to CRLF is treated as unfinished.
- **Two compiles at once.** The script takes a lock, the directory `build.lock` in the
  parent folder (created atomically, removed on exit, also on a signal), with the pid and
  start time of its owner inside. Then it takes one of the same kind for the output folder,
  `<output folder>.build.lock` beside it (or `.build.lock` in it, when only the output folder
  itself can be written); `--download` takes the first only. A lock whose owner is gone (or
  reused its pid) is removed, by one waiter only: it holds `<lock>.reap` while it reads the
  owner again and removes the lock, so two waiters never remove each other's new lock. The
  second compile waits (up to an hour), then finds the first one's result and does not build.
  Where no lock can be made (a folder without write permission, a full disk) the script stops
  at once and names the folder. A waiter stopped just after it makes `<lock>.reap`, before it
  writes its pid there, leaves that folder with no owner; no waiter removes it for two to three
  minutes, and the dead build's lock stays until then, so the next compile can wait that long.
- **Switching it off.** `-d:nimProjStaticNoAutoBuild` stops the compile with the message
  naming the command, as before. `nim buildNative` and `nim buildNativeWindows` run the
  same script in the foreground.

The tools it needs are listed under
[the first compile](guide/getting-started.md#the-first-compile); Ninja is used when present.
Nothing is built by `nimble install`, only by the first compile that needs it. It downloads about 15 MB of pinned source archives from `github.com`
(PROJ, zlib), `www.sqlite.org` (SQLite) and `download.osgeo.org` (libtiff; PROJ's
`download.osgeo.org`, zlib's `zlib.net/fossils` and SQLite's mirrors `www2.sqlite.org` and
`www3.sqlite.org` are the further addresses tried; libtiff has one official site), each
checked against its SHA-256. curl abandons a transfer that stalls (under 1 kB/s for a
minute) and retries on every error where it can (curl 7.71 and newer).
`NIMPROJSTATIC_MIRROR=URL-or-folder` is tried first for every archive (by file name);
`--download` fetches and checks the archives only, to build later without the network.
Measured on a 32-core machine, with the archives already downloaded: 1 min 32 s to
1 min 41 s for Linux x86-64 (7 CPU-minutes, so about 8 minutes on 4 cores), 55 to 92 s for
Windows. It takes about 0.5 GB of disk while building and leaves about 25 MB of
libraries for each system. Every later compile only reads the finished `BUILD-INFO`.

Paths of the build machine are kept out of the libraries: the script passes `-g0` and maps
its build folder with `-ffile-prefix-map` and `-fdebug-prefix-map`; the Windows build also
passes `-s` to zig, which leaves the object's path out of the CodeView records. So the same
tools give the same libraries, byte for byte, in any build folder.

## Maintaining the native archives

Run `sh src/nimProjStatic/native/pack.sh linux-x86_64` to pack an existing build. The
script uses `build.sh --where`, honors `NIMPROJSTATIC_BUILD_ROOT`, and refuses an
incomplete build. Pack each Linux target on a host of that architecture. The script
needs GNU tar and gzip. It writes
`nimProjStatic-native-<PROJ version>-r<recipe>-<target>.tar.gz` in the current directory.
It prints the archive's SHA-256 and size. The top-level directory is named for the
target and contains `BUILD-INFO`, `include/`, `lib/`, `LICENSE`, and `THIRD-PARTY.md`,
including the EPSG terms.

The **Native archives** workflow builds `linux-x86_64`, `linux-aarch64`, and
`windows-x86_64` twice each in separate jobs with fresh build directories and no shared
cache. The Linux builds use AlmaLinux 8 on both architectures for its glibc 2.28 and
GCC 8 libstdc++ baseline. Its CMake 3.26 meets PROJ's CMake 3.22.1 requirement, the
GitHub Actions runtime supports glibc 2.28, and the distribution receives security
updates through May 2029. The workflow keeps both archives as artifacts for each target and
requires the archives to match byte for byte. Before uploading each Linux archive, it links and
runs a PIE that transforms a point with the embedded database. See the [AlmaLinux support schedule](https://wiki.almalinux.org/release-notes/).

The workflow names each action by its full commit and the image by its digest, with the
version in a comment. The packages `dnf` installs are not pinned. A maintainer raises the
pins by hand with a new PROJ version.

A push to `devel` that changes the workflow or `src/nimProjStatic/native/` runs it. When
all comparisons pass, such a run also attests the first archive of each target (GitHub's
signed proof of the workflow and commit that made it) and uploads the three as one
artifact, `attested-archives`. **Run workflow** in GitHub Actions, once the workflow is on
the default branch, only builds and compares.

The workflow publishes nothing and has no right to. A maintainer puts the files into the one
permanent release, `native`, by hand. Before the first upload, create the release once.

```sh
gh release create native --latest=false --repo xrfez/nimProjStatic
```

The tag `native` never moves, and the package's own release stays the latest. Find a green run
with `gh run list --repo xrfez/nimProjStatic --workflow native.yml --branch devel --event push --status success`.
Replace `RUN-ID` with its ID and run this block.

```sh
(
  set -e
  repo=xrfez/nimProjStatic
  gh run download RUN-ID --repo "$repo" --name attested-archives --dir attested
  for archive in attested/*.tar.gz; do
    gh attestation verify "$archive" --repo "$repo" \
      --signer-workflow "$repo/.github/workflows/native.yml" \
      --source-ref refs/heads/devel
  done
  gh release upload native attested/*.tar.gz --repo "$repo"
)
```

- **A published file is never replaced.** `gh release upload` refuses a name that the release
  already has; do not pass `--clobber`. A changed recipe has a new number (`RECIPE` in
  `build.sh`), so its files have new names. When only some of the targets are new, name
  those files in the upload command instead of `attested/*.tar.gz`.
- **The tag has no digit in its name**, because Nimble can read a tag with a digit in it as a
  version of this package, and would then install that commit as the newest one.

Anyone can check an archive with the GitHub CLI: that this repository's workflow built it,
from `devel`, and that no byte has changed since.

```sh
gh attestation verify nimProjStatic-native-9.9.0-r6-linux-x86_64.tar.gz \
  --repo xrfez/nimProjStatic \
  --signer-workflow xrfez/nimProjStatic/.github/workflows/native.yml \
  --source-ref refs/heads/devel
```

## Running it yourself

In this repository:

```sh
nim buildNative          # this machine: build/linux-x86_64 (on x86-64)
nim buildNativeWindows   # build/windows-x86_64, with zig
```

In a project that uses this package, run the script:

```sh
# Nimble (installed packages keep only src/, so the script is under nimProjStatic/):
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh"
sh "$(nimble path nimProjStatic)/nimProjStatic/native/build.sh" windows-x86_64
# Atlas or a checkout in deps/:
sh deps/nimProjStatic/src/nimProjStatic/native/build.sh
```

## One build for several projects

Give the script an output directory and compile with `-d:nimProjStaticDir=<that directory>`.
The path must be absolute; a relative one is refused. On the command line, `"-d:nimProjStaticDir=$PWD/DIR"`
makes it so, with the quotes: they keep a folder with a space in one argument. In `config.nims`, use
`switch("define", "nimProjStaticDir=" & thisDir() & "/DIR")`; `nim.cfg` does not expand
`$projectDir` or `$config` in a define.

```sh
sh .../native/build.sh linux-x86_64 ~/opt/nimProjStatic/linux-x86_64
nim c "-d:nimProjStaticDir=$HOME/opt/nimProjStatic/linux-x86_64" app.nim
```

When several checkouts of this package share an output directory:

- **Builds at the same time are safe for one user on one machine**: the output directory has a
  lock of its own, so one checkout builds and the others wait for its result. They are not safe
  between containers or users that share the directory: neither can signal the other's
  processes (and between containers, neither sees them), so a running build can be taken for
  one that is gone, and both build there.
- **Use package versions with the same pinned sources** (and the same recipe number). Otherwise
  the stamp never matches both, and each rebuilds the directory in its turn.

## The program's own SQLite

PROJ reads `proj.db` through SQLite. By default that is the SQLite in `libsqlite3.a`. A
program that compiles SQLite itself (the amalgamation, with `{.compile.}`) would otherwise
get PROJ running on its SQLite silently, because the linker takes the program's symbols
first. To do that on purpose, compile with `-d:nimProjStaticExternalSqlite`: `libsqlite3.a`
is then left off the link line and the program supplies the `sqlite3_*` symbols. Its SQLite
must be thread-safe (`SQLITE_THREADSAFE=1` or `2`; PROJ opens its database with
`SQLITE_OPEN_FULLMUTEX` and uses it from many threads) and 3.11 or newer (PROJ's CMake
`find_package(SQLite3 3.11 REQUIRED)` and the warning in `SQLiteHandle::open`).
`private/sqlitecheck.nim` has `sqliteProblem()`, which returns why the linked SQLite does
not suit PROJ, or `""`. With this define, `newProjContext` calls it first and raises
`ProjError` carrying that reason when it is not empty, before PROJ opens its database (a
SQLite built with `SQLITE_THREADSAFE=0` would otherwise be used by several threads). The
check is two calls into SQLite (about 4 ns, against about 8 ms for the context itself) and is
made on every call, not cached; without the define it is compiled out, as the bundled SQLite
is known to suit PROJ.

What the check cannot see: a program that switches its SQLite to single-thread mode at run
time (`sqlite3_config(SQLITE_CONFIG_SINGLETHREAD)`), which `sqlite3_threadsafe()` does not
report; and the program's other compile options. PROJ 9.9.0 needs none of them (it uses no
R*Tree, so `SQLITE_ENABLE_RTREE` is not required), but that SQLite does not get the bundled
one's `SQLITE_TEMP_STORE=3` and `SQLITE_OMIT_RANDOMNESS`: it may use its temporary
directory and read `/dev/urandom`.

`tests/tsqliteexternal.nim` compiles the amalgamation from the
native build's source folder into a program, once thread-safe and once with
`SQLITE_THREADSAFE=0`, and checks both outcomes.

## Where each checksum comes from

The pins in `build.sh` are SHA-256 of the archives as first downloaded by the author of this
package, then compared with what the upstream publishes:

| Archive | SHA-256 pinned | Compared with |
|---|---|---|
| `proj-9.9.0.tar.gz` | `791a0610...e2bcf3` | The release asset on GitHub (the pinned copy) and `download.osgeo.org/proj/` give the same SHA-256. The folder also has `proj-9.9.0.tar.gz.md5` (`50ed234d73d68f7bf4378e9a020a40a7`), which the file matches: MD5 only, and on the same host as the file. No signature is published. |
| `sqlite-amalgamation-3540100.zip` | `0a9c8e34...30ad1f9` | `www.sqlite.org/download.html` publishes SHA3-256, not SHA-256: `92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30`; the downloaded file's SHA3-256 (computed with Python's `hashlib`) is the same. The SHA-256 pinned here is therefore our own computation of a file whose SHA3-256 the upstream confirms. |
| `zlib-1.3.1.tar.gz` | `9a93b2b7...72df23` | The GitHub release asset (pinned) and `zlib.net/fossils/zlib-1.3.1.tar.gz` give the same SHA-256. The release also has a detached signature (`.asc`, GPG), not verified here: no `gpg` on the build machine. zlib.net's front page now lists only zlib 1.4 with its hashes, so it no longer states one for 1.3.1. |
| `tiff-4.7.1.tar.gz` | `f698d94f...fe9b69` | Downloaded twice from `download.osgeo.org/libtiff/` (the second time on 2026-11-29, after 502 errors and stalled transfers), both with this SHA-256. The folder has `tiff-4.7.1.tar.gz.sig` (GPG), not verified (no `gpg`, and the signing key is not in hand); the release page on libtiff.gitlab.io lists no checksum. So this one is "our first download, repeated", and no upstream checksum. |

The sources' comparison dates are 2026-11-29. A pin that is only ours (libtiff) is no weaker
than the others against corruption in transit, which the SHA-256 check does catch, but it
does not prove that the upstream site served what its maintainers released.

## The result

The result, in `OUTDIR` (default `build/<target>/` beside `nimProjStatic.nimble`):

```
BUILD-INFO      the stamp, written last; the Nim code refuses anything but a finished PROJ build
include/        proj.h, geodesic.h, sqlite3.h, zlib.h, ...
lib/            libproj.a libtiff.a libz.a libsqlite3.a
```

`src/nimProjStatic/private/abi.nim` asks `nativebuild.nim` for that directory at compile
time and links:

- Linux: the four archives (three with `-d:nimProjStaticExternalSqlite`), `-lstdc++ -lm -lpthread -ldl`
- Windows: the four archives, `-lc++ -lshell32 -lole32` (zig's libc++)

Targets: `linux-x86_64` and `linux-aarch64` (on a machine of that kind, with its `cc` and
`c++`), `windows-x86_64` (from Linux, with zig: a toolchain file in the build tree sets
`zig cc`/`zig c++ -target x86_64-windows-gnu`).

Environment: `CC`, `CXX` (Linux compilers), `JOBS` (parallel jobs, default all cores),
`KEEP_WORK=1` (keep the build trees in `OUTDIR/work`), `NIMPROJSTATIC_BUILD_ROOT`,
`NIMPROJSTATIC_MIRROR`. Options: `--quiet` (log to `build-<target>.log`, print the end of it
on failure), `--where` (build nothing; print the directory, its completion status and the log path),
`--download` (fetch and check the sources only), `--stamp` (print the `BUILD-INFO` a
finished build of this recipe has, for any target on any computer). Folders with
spaces in their names work.
