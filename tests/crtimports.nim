# Shared by the tests: which functions a Windows program takes from msvcrt.dll.

import std/[os, strutils, tempfiles]

const crtNeutral = ["_environ", "_setjmp", "sscanf", "swprintf"]
  # GCC's import library for UCRT has none of them.
  # _environ: Nim's putEnv compares it with nil, no more.
  # _setjmp (winpthreads), sscanf and swprintf (libproj.a) touch nothing but the
  # memory they are given.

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
  result = @[]
  var
    libraries = 0
    inMsvcrt = false
  for line in lines(table):
    # "\tDLL Name: msvcrt.dll", a heading, "\t10fbe66\t   92  _lock"..., "".
    let fields = line.splitWhitespace
    if line.contains("DLL Name: "):
      inc libraries
      inMsvcrt = fields[^1].toLowerAscii == "msvcrt.dll"
    elif fields.len == 0:
      inMsvcrt = false
    elif inMsvcrt and fields.len == 3 and fields[^1] notin crtNeutral:
      result.add fields[^1]
  doAssert libraries > 0, "no import table in " & program
