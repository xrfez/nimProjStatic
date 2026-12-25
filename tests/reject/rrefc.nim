## Expect: nimProjStatic: compile with --mm:orc
## The setting is in rrefc.nim.cfg. Seen to fail with the check in private/abi.nim removed.
## Given `--mm:arc` (or atomicArc) to the runner, it compiles and the runner says FAIL: the
## command line wins over the .cfg, and the runner passes its flags to every test.
import nimProjStatic

discard newProjContext()
