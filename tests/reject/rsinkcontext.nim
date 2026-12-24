## Expect: '=dup' is not available for type <ProjContext>
import nimProjStatic

proc keep(c: sink ProjContext) =
  discard c.gridDirectories

let a = newProjContext()
keep(a)
discard a.gridDirectories
