## Expect: '=copy' is not available for type <Transformer>
import nimProjStatic

let ctx = newProjContext()
let a = ctx.newTransformer("EPSG:4326", "EPSG:3857")
let b = a
discard a.transform(Coord())
discard b.transform(Coord())
