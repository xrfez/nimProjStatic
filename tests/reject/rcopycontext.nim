## Expect: '=copy' is not available for type <ProjContext>
import nimProjStatic

let a = newProjContext()
let b = a
discard a.gridDirectories
discard b.gridDirectories
