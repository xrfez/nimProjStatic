# Shared by the tests: which functions a Windows program takes from msvcrt.dll.

import std/[os, strutils, tempfiles]

const crtNeutral = ["_environ", "_setjmp", "sscanf", "swprintf"]
  # GCC's import library for UCRT has none of them.
  # _environ: Nim's putEnv compares it with nil, no more.
  # _setjmp (winpthreads), sscanf and swprintf (libproj.a) touch nothing but the
  # memory they are given.

proc foreignCrtNames*(table: string): seq[string] =
  ## The functions imported from msvcrt.dll beside the neutral ones, in the file
  ## `table`, which holds what `objdump -p` prints. Fails when msvcrt.dll is
  ## listed and no function of it could be read.
  result = @[]
  var
    libraries, functions = 0
    msvcrtListed, inMsvcrt, inRows = false
  for line in lines(table):
    # "\tDLL Name: msvcrt.dll", a heading that starts with "vma:", one row for each
    # function, "". The name is a row's last field: binutils 2.40 prints two before
    # it (vma, hint), 2.47 three (vma, ordinal, hint).
    let fields = line.splitWhitespace
    if line.contains("DLL Name: "):
      inc libraries
      inMsvcrt = fields[^1].toLowerAscii == "msvcrt.dll"
      msvcrtListed = msvcrtListed or inMsvcrt
      inRows = false
    elif fields.len == 0:
      inMsvcrt = false
    elif inRows and inMsvcrt:
      inc functions
      if fields[^1] notin crtNeutral:
        result.add fields[^1]
    elif fields[0] == "vma:":
      inRows = true
  doAssert libraries > 0, "no import table"
  doAssert functions > 0 or not msvcrtListed, "no row of msvcrt.dll was read"

proc foreignCrtImports*(program: string): seq[string] =
  ## The functions `program` (an .exe or .dll) imports from msvcrt.dll beside the
  ## neutral ones. PROJ runs on UCRT: any other could be given a stream, a heap
  ## block, a thread or a locale of UCRT's. Reads the import table with `objdump`.
  # Through a file: Nim reads a Windows pipe one character at a time, and the
  # table of a program with PROJ is 6 MB.
  let table = genTempPath("nimProjStatic-", ".txt")
  let code =
    execShellCmd("objdump -p " & quoteShell(program) & " > " & quoteShell(table))
  defer:
    removeFile(table)
  doAssert code == 0, "objdump -p " & program & ": exit " & $code
  result = foreignCrtNames(table)
