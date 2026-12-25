## Expect: nimProjStatic: compile with --mm:orc
## The setting is in rrefc.nim.cfg. Seen to fail with the check in private/core.nim removed.
import nimProjStatic

discard newProjContext()
