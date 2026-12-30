# Installs a finished archive of the native libraries on a Windows computer, with
# what Windows 10 (1803) and newer have: curl.exe, certutil.exe and tar.exe.
#
#   nim e fetch.nims ROOT TARGET ARCHIVE SHA256 URL...
#
# private/nativebuild.nim runs this by itself during a compile. build.sh does it
# elsewhere, and has the table of checksums.
#
# ROOT     an absolute path: the archive's folder TARGET ends up there. Made when missing.
# SHA256   64 small hex digits.
# URL      http://, https:// or file://, or a file's path. The next one is tried
#          only when nothing was received: a file with another SHA-256 ends it.
#
# Everything happens in a folder of this run's own, ROOT\TARGET.partN, which is
# renamed when it is finished. So there is no lock: of two runs at once, the second
# finds the first one's TARGET and leaves it. A TARGET with other contents is replaced
# only when it has a file PREBUILT, which this script and build.sh write; any
# other is the user's and stays. A run that is killed leaves its .partN behind.
#
# Exit code 0: TARGET is installed. 3: ROOT cannot be written. 1: any other error.

import std/[os, strutils]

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
  urls = args[5 .. ^1]
  # By full path: another tar on PATH, such as Git's, takes "C:" for a host.
  system32 = getEnv("SystemRoot") & r"\System32\"

proc run(program, arguments: string): bool =
  # Runs a program, not through a shell, in the folder of the last `cd` (gorgeEx
  # would use this script's). The tools get plain names inside ROOT: not each of them
  # is known to read every letter of a user's path.
  try:
    exec system32 & program & " " & arguments
    result = true
  except OSError:
    result = false

proc cmd(command: string): bool =
  # What only cmd.exe does: its own commands, and output to a file. /d leaves out
  # the user's AutoRun.
  run("cmd.exe", "/d /c " & command)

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

proc sameFiles(mine, other: string): bool =
  # Whether `other` has every file of `mine`, with the same contents.
  result = true
  try:
    for file in listFiles(mine):
      let twin = other / file.extractFilename
      result = result and fileExists(twin) and readFile(file) == readFile(twin)
    for dir in listDirs(mine):
      result = result and sameFiles(dir, other / dir.extractFilename)
  except IOError, OSError: # another run is replacing it
    result = false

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
    discard
      cmd(system32 & "certutil.exe -hashfile " & Received & " SHA256 > " & HashOutput)
    let said = readFile(HashOutput)
    # The line's place and the words around it depend on the version and language
    # of Windows, and old versions put blanks between the bytes.
    if sum notin said.replace(" ", "").toLowerAscii.splitLines:
      result =
        url & ": certutil.exe does not confirm SHA-256 " & sum &
        "; nothing was installed. It said:\n" & said.strip
    elif not run("tar.exe", "-xzf " & Received & " --strip-components=1"):
      result = "tar.exe could not unpack " & archive & "; nothing was installed"
    else:
      rmFile Received
      rmFile HashOutput
      writeFile("PREBUILT", archive & " " & sum & "\n")

proc install(part, old: string): string =
  # Gives `part` the name TARGET; the result says what went wrong, or is "".
  var
    done = false
    tries = 0
  while not done and result.len == 0:
    if dirExists(target) and sameFiles(part, target):
      done = true
    elif dirExists(target) and not fileExists(target / "PREBUILT"):
      result =
        root / target & " holds no finished build of this recipe, and no file PREBUILT " &
        "says that it was downloaded, so it was left as it is. Move it away or delete " &
        "it, and compile again"
    else:
      # `ren` never puts a folder into one that is there, as mvDir does, and it fails
      # while a program has a file open in the folder: a compile that links with it, or
      # a virus scanner.
      done =
        (not dirExists(target) or cmd("ren " & target & " " & old)) and
        cmd("ren " & part & " " & target)
      if not done:
        inc tries
        if tries == 10:
          result =
            "cannot rename " & root / part & " to " & target &
            ". Another program, such as a virus scanner, may hold a file in one of " &
            "the two: compile again"
        else:
          echo "== waiting: ", root / target, " cannot be replaced yet"
          discard cmd(system32 & "ping.exe -n 2 127.0.0.1 > nul") # waits a second

proc cannotWrite(why: string) =
  echo "error: cannot write in the folder ", root, ": ", why
  quit 3

if root.replace('/', '\\').startsWith(r"\\"):
  # It would work in the Windows folder instead.
  cannotWrite "cmd.exe cannot work in a network folder"
if not dirExists(root):
  # mkDir ends the script with an IOError that it cannot catch.
  discard cmd("md " & quoteShell(root.replace('/', '\\')))
if not dirExists(root):
  cannotWrite "it is not there and cannot be made"
cd root

var
  part = ""
  n = 0
while part.len == 0:
  inc n
  let name = target & ".part" & $n
  if not dirExists(name & ".old"):
    if cmd("md " & name): # one step: it fails on a name that another run has taken
      part = name
    elif not dirExists(name):
      cannotWrite "no folder can be made there"

var error = ""
try:
  cd part
  error = unpack()
  cd root
  if error.len == 0:
    error = install(part, part & ".old")
finally:
  cd root
  for left in [part, part & ".old"]:
    try:
      rmDir left
    except OSError:
      echo "== left behind: ", root / left
if error.len > 0:
  echo "error: ", error
  quit 1
