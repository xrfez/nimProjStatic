## Guard test: the pages people and coding agents read (README.md and docs/) are true. It fails
## when a link leads nowhere (a file or a heading), when a page cannot be reached from
## docs/index.md, when README.md grows past `ReadmeLines`, does not lead to docs/index.md or has
## no example, when docs/api.md is not what `nim apidoc` writes, and when an example does not
## compile and run.
##
## Examples: the `nim` code blocks of a page are built as one program, each in a module of its
## own, and run in an empty folder, in the environment of the caller (the runner's decoys). A
## block that is not a whole example has a second word after `nim`: "```nim fragment".
##
## docs/api.md is compared only with the Nim that wrote it, since another version may lay the
## declarations out in another way: CI's, `NIM_VERSION` in the top-level `env:` of
## .github/workflows/ci.yml. Linux only: Windows CI has the tests without the source tree.
##
## Seen to fail with each of these, one at a time: a dead link, a link to a heading that is not
## there, a page not linked from docs/index.md, README.md over 150 lines, README.md without its
## link to docs/index.md or without an example, docs/api.md changed by hand, an example with a
## failing doAssert, and no `NIM_VERSION` in ci.yml. In a copy of the pages, a second example in
## docs/guide/find-a-crs.md without its std/strutils import passed with pooled imports and failed
## in its own module with "undeclared identifier: 'toUpperAscii'".
##
## It also fails when an example holds `isMainModule`: the examples are imported, so a block under
## it would be skipped. Seen to fail with a scratch page whose example was `when isMainModule:`
## over `doAssert false`; with the check removed, that page passed.

when defined(linux):
  import std/[os, osproc, sets, strutils, tables]
  from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
  import ../tools/apidoc

  const ReadmeLines = 150

  type Place = enum
    text ## an ordinary line
    fence ## the line that opens or closes a code block
    code ## a line of a block that is no whole Nim example
    example ## a line of a whole Nim example

  iterator places(page: string): (Place, string) =
    ## Each line of `page` with where it stands. A block opens with three or more backticks or
    ## tildes and closes with at least as many of the same; its first word is the language.
    var open = ""
    var inside = text
    for line in readFile(page).splitLines:
      let bare = line.strip
      var mark = ""
      if bare.startsWith("```") or bare.startsWith("~~~"):
        mark =
          bare[0].repeat(bare.len - bare.strip(trailing = false, chars = {bare[0]}).len)
      let info = bare.substr(mark.len).splitWhitespace
      if open.len == 0 and mark.len > 0:
        open = mark
        inside = if info.len == 1 and info[0].toLowerAscii == "nim": example else: code
        yield (fence, line)
      elif open.len > 0 and mark.startsWith(open) and info.len == 0:
        open = ""
        yield (fence, line)
      elif open.len > 0:
        yield (inside, line)
      else:
        yield (text, line)

  proc links(page: string): seq[string] =
    ## Where the Markdown links of `page` lead, headings included, code blocks left out.
    for place, line in page.places:
      if place == text:
        var at = line.find("](")
        while at >= 0:
          let stop = line.find(')', at)
          if stop < 0:
            break
          let target = line.substr(at + 2, stop - 1)
          if target.len > 0 and ":" notin target:
            result.add target
          at = line.find("](", stop)

  proc headings(page: string): HashSet[string] =
    ## The names a repository page gives the headings of `page`: small letters, "-" for a
    ## space, other marks left out; the second of the same name ends in "-1".
    var seen: CountTable[string]
    for place, line in page.places:
      let title = line.strip(trailing = false, chars = {'#'})
      if place == text and title.len < line.len and title.startsWith(" "):
        var name = ""
        for letter in title.strip.runes:
          if letter == Rune(' '):
            name.add '-'
          elif letter.isAlpha or letter.size > 1 or char(letter) in Digits + {'-', '_'}:
            name.add $letter.toLower
        result.incl(
          if seen[name] == 0:
            name
          else:
            name & "-" & $seen[name]
        )
        seen.inc name

  proc examples(page: string): seq[string] =
    ## The page's whole Nim examples in order, with their imports and indentation.
    result = @[]
    var before = text
    for place, line in page.places:
      if place == example:
        doAssert "isMainModule" notin line,
          page & ": an example is imported, so what is under isMainModule never runs"
        if before != example:
          result.add ""
        result[^1].add line & "\n"
      before = place

  proc ciNim(root: string): string =
    ## The Nim version CI uses: `NIM_VERSION` in the top-level `env:` of ci.yml.
    var inEnv = false
    for line in lines(root / ".github" / "workflows" / "ci.yml"):
      if not line.startsWith(" "):
        inEnv = line == "env:"
      elif inEnv and line.strip.startsWith("NIM_VERSION:"):
        result = line.split(':', 1)[1].strip(chars = {' ', '\'', '"'})
    doAssert result.len > 0, "ci.yml has no NIM_VERSION in its top-level env:"

  proc main() =
    let root = currentSourcePath().parentDir.parentDir
    let index = root / "docs" / "index.md"
    var pages = @[root / "README.md"]
    for page in walkDirRec(root / "docs"):
      if page.endsWith(".md"):
        pages.add page

    for page in pages:
      for link in page.links:
        let parts = link.split('#', 1)
        let target =
          if parts[0].len == 0:
            page
          else:
            page.parentDir / parts[0]
        doAssert fileExists(target) or dirExists(target),
          page.relativePath(root) & " links to " & link & ", which is not there"
        if parts.len == 2 and target.endsWith(".md"):
          doAssert parts[1] in target.headings,
            page.relativePath(root) & " links to " & link &
              ", a heading that is not there"

    var reached = [index].toHashSet
    var next = @[index]
    while next.len > 0:
      let page = next.pop
      for link in page.links:
        let target = normalizedPath(page.parentDir / link.split('#')[0])
        if target.endsWith(".md") and fileExists(target) and
            not reached.containsOrIncl(target):
          next.add target
    for page in pages[1 .. ^1]:
      doAssert page in reached,
        page.relativePath(root) & " cannot be reached from docs/index.md"

    let readme = readFile(root / "README.md")
    doAssert readme.countLines - ord(readme.endsWith("\n")) <= ReadmeLines,
      "README.md has over " & $ReadmeLines & " lines: move detail to docs/"
    doAssert "docs/index.md" in links(root / "README.md"),
      "README.md does not lead to docs/index.md"
    doAssert examples(root / "README.md").len > 0, "README.md has no example"

    let wrote = ciNim(root)
    if NimVersion == wrote:
      doAssert readFile(root / "docs" / "api.md") == apiText(root),
        "docs/api.md is out of date: run `nim apidoc`"
    else:
      echo "docs/api.md not compared: Nim ", wrote, " writes it, this is ", NimVersion

    let scratch = getTempDir() / "nimProjStatic-pages-" & $getCurrentProcessId()
    createDir(scratch / "run")
    defer:
      removeDir(scratch)
    for i, page in pages:
      let snippets = page.examples
      if snippets.len > 0:
        let name = "page" & $i
        let file = scratch / name & ".nim"
        var program = ""
        for j, snippet in snippets:
          let moduleName = name & "_example" & $(j + 1)
          writeFile(scratch / moduleName & ".nim", snippet)
          program.add "import " & moduleName & "\n"
        writeFile(file, program)
        let (output, exitCode) = execCmdEx(
          quoteShellCommand(
            [
              getCurrentCompilerExe(),
              "r",
              "--skipParentCfg",
              "--hints:off",
              "--warnings:off",
              "--path:" & root / "src",
              "--nimcache:" & scratch / "cache" & $i,
              file,
            ]
          ),
          workingDir = scratch / "run",
        )
        doAssert exitCode == 0,
          "the examples of " & page.relativePath(root) & " fail:\n" & output

  main()
