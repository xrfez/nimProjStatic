## Expect: nimProjStatic: compile with --mm:orc
## The setting is in rrefc.nim.cfg. Seen to fail with the check in private/abi.nim removed,
## and with it moved into private/core.nim, below the import of ./nativebuild: then the
## cfg's probe flags (no build started, no build folder) give "no finished build of this recipe".
## Given `--mm:arc` (or atomicArc) to the runner, it stops on the missing native build instead
## and the runner says FAIL: the command line wins over the .cfg, and the runner passes its
## flags to every test.
import nimProjStatic

discard newProjContext()
