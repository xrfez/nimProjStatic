## Generates docs/api.md from the public declarations and doc comments.
##
## Run `nim apidoc` or `nim r tools/apidoc.nim` from the repository root.
## A public entry with no doc comment is an error.

import std/[algorithm, json, os, osproc, sequtils, strtabs, strutils, tables, tempfiles]
import packages/docutils/highlite

const Main = "nimProjStatic"

proc statements(source, keyword: string): seq[string] =
  ## Top-level statements, with continuations joined and the keyword removed.
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#', maxsplit = 1)[0]
    if line == keyword or line.startsWith(keyword & " "):
      result.add line.substr(keyword.len).strip
      open = true
    elif open and line.startsWith(" ") and not line.isEmptyOrWhitespace:
      result[^1].add " " & line.strip
    elif not line.isEmptyOrWhitespace:
      open = false

proc imported(source: string): Table[string, string] =
  ## Map local module names to import paths, including bracketed imports.
  for text in source.statements("import"):
    var folder = ""
    for part in text.replace("[", "[,").split(','):
      let item = part.strip
      if item.endsWith("["):
        folder = item[0 .. ^2]
      else:
        let words = item.strip(chars = {']', ' '}).split(" as ")
        let path = (folder & words[0].strip).replace(" ", "")
        result[words[^1].strip.split('/')[^1]] = path
        if item.endsWith("]"):
          folder = ""

proc docCommand(
    args: openArray[string], root: string, env: StringTableRef = nil
): string =
  let command = quoteShellCommand(args)
  let (output, code) = execCmdEx(command, env = env, workingDir = root)
  if code != 0:
    raise newException(OSError, command & " exited with " & $code & "\n" & output)
  result = output

proc commandEnv(key, val: string): StringTableRef =
  ## The current environment plus one variable. `execCmdEx` replaces the
  ## environment when `env` is not nil, so the child must still see `PATH`.
  result = newStringTable(modeCaseSensitive)
  for k, v in envPairs():
    result[k] = v
  result[key] = val

proc nativeDocDir(root, scratch: string): string =
  # jsondoc checks the native build at compile time even with examples skipped.
  # Its scratch directory supplies the stamp and paths checked by the binding.
  # The documentation compiler never passes these files to a linker.
  result = scratch / "native"
  createDir(result / "lib")
  createDir(result / "include")
  let stamp = docCommand(
    [
      "sh",
      root / "src/nimProjStatic/native/build.sh",
      "--stamp",
      "linux-x86_64",
      result,
    ],
    scratch,
    commandEnv("NIMPROJSTATIC_BUILD_ROOT", scratch),
  )
  writeFile(result / "BUILD-INFO", stamp)
  for file in [
    "lib/libproj.a", "lib/libtiff.a", "lib/libz.a", "lib/libsqlite3.a",
    "include/proj.h", "include/geodesic.h",
  ]:
    writeFile(result / file, "")

proc signature(entry: JsonNode): (string, string) =
  ## Keep the declaration and put the compiler's raises list in prose.
  var code = entry["code"].getStr.strip
  let pragma = code.rfind("{.")
  if entry["type"].getStr in ["skProc", "skIterator"] and pragma >= 0:
    let effects = code[pragma .. ^1].splitWhitespace.join(" ")
    let at = effects.find("raises: [")
    if at >= 0:
      let what = effects.substr(at + "raises: [".len).split(']', maxsplit = 1)[0].strip
      if what.len == 0:
        result[1] = "Raises nothing."
      else:
        let names = what.split(", ").deduplicate
        result[1] = "Raises " & names.mapIt("`" & it & "`").join(", ") & "."
      code = code[0 ..< pragma].strip
  result[0] = code.replace("0x7FF0000000000000'f64", "Inf")

proc attachedComment(source: string, lineNo: int): string =
  ## Recover the doc lines immediately after the routine's body delimiter.
  let lines = source.splitLines
  let declaration = lines[lineNo - 1 ..^ 1].join("\n")
  var token: GeneralTokenizer
  initGeneralTokenizer(token, declaration)
  getNextToken(token, langNim)
  var offset, depth = 0
  var quoted = false
  for i in lineNo - 1 ..< lines.len:
    let line = lines[i]
    let lineEnd = offset + line.len
    while token.start < lineEnd:
      let c = declaration[token.start]
      if token.kind == gtPunctuation and c == '`':
        quoted = not quoted
      elif not quoted:
        if token.kind == gtPunctuation:
          case c
          of '(', '[', '{':
            inc depth
          of ')', ']', '}':
            dec depth
          else:
            discard
        elif c == '=' and depth == 0:
          if token.start - offset + 1 == line.strip(leading = false).len:
            for j in i + 1 ..< lines.len:
              let comment = lines[j].strip
              if not comment.startsWith("##"):
                break
              result.add comment.substr(if comment.startsWith("## "): 3 else: 2) & "\n"
          return result.strip
      getNextToken(token, langNim)
    if depth == 0:
      break
    offset = lineEnd + 1

proc description(entry: JsonNode, source: string): string =
  result = entry{"description"}.getStr
  if result.len == 0 and
      entry["type"].getStr in [
        "skProc", "skFunc", "skIterator", "skTemplate", "skMacro"
      ]:
    # jsondoc omits the comment of some routines.
    result = attachedComment(source, entry["line"].getInt)
  if result.len == 0:
    raise newException(
      ValueError, entry["name"].getStr.strip(chars = {'`'}) & " has no doc comment"
    )

proc render(entry: JsonNode, source: string): string =
  let (code, raises) = entry.signature
  result =
    "\n### `" & entry["name"].getStr.strip(chars = {'`'}) & "`\n\n```nim fragment\n" &
    code & "\n```\n"
  let comment = entry.description(source)
  if comment.len > 0:
    result.add "\n" & comment & "\n"
  if raises.len > 0:
    result.add "\n" & raises & "\n"

proc moduleDoc(doc: JsonNode): string =
  ## jsondoc leaves HTML character references in module prose under --raw.
  doc["moduleDescription"].getStr.multiReplace(
    ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")
  )

proc apiText*(root: string): string =
  ## Return the Markdown API reference for the repository at `root`.
  ## Raises `ValueError` when a public entry has no doc comment.
  let root = root.absolutePath
  let main = readFile(root / "src" / Main.addFileExt("nim"))
  let imports = main.imported
  let scratch = createTempDir("apidoc-", "")
  defer:
    removeDir(scratch)
  let native = nativeDocDir(root, scratch)
  let jsonDir = scratch / "json"
  discard docCommand(
    [
      getCurrentCompilerExe(),
      "jsondoc",
      "--skipParentCfg",
      "--skipUserCfg",
      "--path:src",
      "--os:linux",
      "--cpu:amd64",
      "--project",
      "--raw",
      "--docCmd:skip",
      "--hints:off",
      "--nimcache:" & scratch / "cache",
      "--outdir:" & jsonDir,
      "-d:nimProjStaticNoAutoBuild",
      "-d:nimProjStaticDir=" & native,
      "src/" & Main.addFileExt("nim"),
    ],
    root,
  )

  let mainDoc = parseFile(jsonDir / Main.addFileExt("json"))
  result =
    "# " & Main & " API\n\n" & mainDoc.moduleDoc &
    "\n\nSee the [README](../README.md) for examples. Regenerate this page with `nim apidoc`.\n"
  for entry in mainDoc["entries"]:
    result.add entry.render(main)
  var titles: seq[string] = @[]
  for exp in main.statements("export"):
    for name in exp.split(','):
      titles.add imports[name.strip]
  titles.sort
  for title in titles:
    let doc = parseFile(jsonDir / title.addFileExt("json"))
    let source = readFile(root / "src" / title.addFileExt("nim"))
    result.add "\n## " & title & "\n\n" & doc.moduleDoc & "\n"
    let moduleImports = source.imported
    for exp in source.statements("export"):
      for item in exp.split(','):
        let qualified = item.strip.split('.', maxsplit = 1)
        let origin = title.parentDir / moduleImports[qualified[0]]
        let originDoc = parseFile(jsonDir / origin.addFileExt("json"))
        let originSource = readFile(root / "src" / origin.addFileExt("nim"))
        for entry in originDoc["entries"]:
          if entry["name"].getStr == qualified[1]:
            result.add entry.render(originSource)
    for entry in doc["entries"]:
      result.add entry.render(source)

when isMainModule:
  let root = currentSourcePath().parentDir.parentDir
  writeFile(root / "docs" / "api.md", apiText(root))
  echo "docs/api.md written"
