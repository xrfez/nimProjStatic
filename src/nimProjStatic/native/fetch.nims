# Installs a finished archive of the native libraries on a Windows computer, with
# what Windows 10 (1803) and newer have: curl.exe, certutil.exe, tar.exe and fc.exe.
#
#   nim e fetch.nims ROOT TARGET ARCHIVE SHA256 STAMP REQUIRED_FILES URL...
#
# private/nativebuild.nim runs this by itself during a compile. build.sh does it
# elsewhere, and has the table of checksums.
#
# ROOT     an absolute path: the archive's folder TARGET ends up there. Made when missing.
# SHA256   64 small hex digits.
# STAMP    the expected BUILD-INFO text.
# REQUIRED_FILES   space-separated paths within TARGET, in addition to BUILD-INFO.
# URL      http://, https:// or file://, or a file's path. The next one is tried
#          only when nothing was received: a file with another SHA-256 ends it.
#
# Everything happens in a folder of this run's own, ROOT\TARGET.partN, which is
# renamed when it is finished. So there is no lock: of two runs at once, the second
# uses the first one's TARGET if it has the same build files. An occupied TARGET
# with different contents stops the install, and so does one that another program
# keeps from being read for all of ten tries. A killed run can leave its .partN behind.
#
# Exit code 0: TARGET is installed. 3: ROOT cannot be written. 1: any other error.

import std/[os, sequtils, strutils]

mode = ScriptMode.Silent

const
  Received = "archive.tar.gz"
  HashOutput = "sha256.txt"

var args: seq[string] = @[]
for i in 1 .. paramCount():
  args.add paramStr(i)
while not args[0].endsWith(".nims"): # nim's own arguments
  args.delete 0

let
  root = args[1]
  target = args[2]
  archive = args[3]
  sum = args[4]
  stamp = args[5]
  requiredFiles = args[6].splitWhitespace
  urls = args[7 .. ^1]
  # By full path: another tar on PATH, such as Git's, takes "C:" for a host.
  system32 = getEnv("SystemRoot") & r"\System32\"

proc run(program, arguments: string): bool =
  # Runs a program, not through a shell, in the folder of the last `cd` (gorgeEx
  # would use this script's). The tools get plain names inside ROOT: not each of them
  # is known to read every letter of a user's path.
  try:
    exec quoteShellWindows(system32 & program) & " " & arguments
    result = true
  except OSError:
    result = false

proc cmd(command: string): bool =
  # /d skips AutoRun. Delayed expansion inserts quoted paths after cmd has
  # interpreted percent references and metacharacters in the command.
  run("cmd.exe", "/d /v:on /s /c \"" & command & "\"")

proc receive(url: string): bool =
  echo "== download ", url
  if "://" in url:
    result = run(
      "curl.exe",
      "-fsSL --retry 5 --retry-delay 3 --connect-timeout 30 --speed-limit 1024 " &
        "--speed-time 60 -o " & Received & " " & quoteShell(url),
    )
  else:
    try:
      cpFile url, Received
      result = true
    except OSError as e:
      echo e.msg
      result = false

type Comparison = enum
  same
  different
  unreadable

proc compare(mine, other: string): Comparison =
  # Whether `other` has every file of `mine`, with the same contents. fc.exe reads
  # them: NimScript cannot catch the failure of readFile when another program holds one.
  result = same
  for file in listFiles(mine):
    if result == same:
      let
        twin = other / file.extractFilename
        fc =
          "\"!SystemRoot!\\System32\\fc.exe\" /b \"" & file & "\" \"" & twin &
          "\" > nul 2>&1"
      if not fileExists(twin):
        result = different
      elif not cmd(fc):
        # Only 1 means that both were read; the file can be free again by now.
        if cmd(fc & " & (if errorlevel 1 if not errorlevel 2 exit 0) & exit 1"):
          result = different
        else:
          result = unreadable
  for dir in listDirs(mine):
    if result == same:
      result = compare(dir, other / dir.extractFilename)

proc unpack(): string =
  # Fills the current folder; the result says what went wrong, or is "".
  var url = ""
  for candidate in urls:
    if url.len == 0 and receive(candidate):
      url = candidate
  if url.len == 0:
    result =
      "could not download " & archive & ". Check the network and the proxy, or put the " &
      "file, fetched elsewhere, in a folder and set NIMPROJSTATIC_MIRROR to that folder"
  else:
    # When certutil.exe fails, what it says has no such line either.
    discard cmd(
      "\"!SystemRoot!\\System32\\certutil.exe\" -hashfile \"" & Received &
        "\" SHA256 > \"" & HashOutput & "\""
    )
    let said = readFile(HashOutput)
    # The line's place and the words around it depend on the version and language
    # of Windows, and old versions put blanks between the bytes.
    if sum notin said.replace(" ", "").toLowerAscii.splitLines:
      result =
        url & ": certutil.exe does not confirm SHA-256 " & sum &
        "; nothing was installed. It said:\n" & said.strip
    elif not run("tar.exe", "-xzf " & Received & " --strip-components=1"):
      result = "tar.exe could not unpack " & archive & "; nothing was installed"
    elif not fileExists("BUILD-INFO") or readFile("BUILD-INFO") != stamp or
        not requiredFiles.allIt(fileExists(it)):
      result =
        archive & " holds no finished build of this recipe; nothing was installed"
    else:
      rmFile Received
      rmFile HashOutput
      writeFile("PREBUILT", archive & " " & sum & "\n")

proc install(part: var string): string =
  # Gives `part` the name TARGET; the result says what went wrong, or is "".
  for tries in 1 .. 10:
    # Unlike mvDir, ren fails if TARGET already exists.
    if cmd("ren \"" & part & "\" \"" & target & "\""):
      part = "" # Another run can now take this staging name.
      break
    let occupied = dirExists(target) or fileExists(target)
    if occupied:
      let found = compare(part, target)
      if found == different:
        result =
          root / target & " holds no finished build of this recipe. Move it away or " &
          "delete it, and compile again"
      if found != unreadable:
        break
    if tries == 10 and occupied:
      result =
        "cannot read every file in " & root / target &
        ". Another program, such as a virus scanner, may hold one: compile again"
    elif tries == 10:
      result =
        "cannot rename " & root / part & " to " & target &
        ". Another program, such as a virus scanner, may hold a file in the staging " &
        "folder: compile again"
    else:
      echo "== waiting: ",
        root / target, (if occupied: " cannot be read yet" else: " cannot be named yet")
      discard cmd("\"!SystemRoot!\\System32\\ping.exe\" -n 2 127.0.0.1 > nul")

proc cannotWrite(why: string) =
  echo "error: cannot write in the folder ", root, ": ", why
  quit 3

if root.replace('/', '\\').startsWith(r"\\"):
  # It would work in the Windows folder instead.
  cannotWrite "cmd.exe cannot work in a network folder"
if not dirExists(root):
  # NimScript cannot catch the IOError from mkDir if a path component is a file.
  for dir in parentDirs(root):
    if fileExists(dir):
      cannotWrite dir & " is a file"
  try:
    mkDir root
  except OSError as e:
    cannotWrite e.msg
cd root

var
  part = ""
  n = 1
  failed = false # `md` of this name, with nothing there
while part.len == 0:
  let name = target & ".part" & $n
  if cmd("md \"" & name & "\""): # one step: it fails on a name another run has taken
    part = name
  elif dirExists(name):
    inc n
    failed = false
  elif failed:
    cannotWrite "no folder can be made there"
  else:
    failed = true # That run can have renamed its folder in between.

var error = ""
try:
  cd part
  error = unpack()
  cd root
  if error.len == 0:
    error = install(part)
finally:
  cd root
  if part.len > 0:
    try:
      rmDir part
    except OSError:
      echo "== left behind: ", root / part
if error.len > 0:
  echo "error: ", error
  quit 1
