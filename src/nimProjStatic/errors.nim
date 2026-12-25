## The exceptions this package raises for what PROJ reports.
##
## Every one is a `ProjError`, which carries PROJ's message and its error
## number. Catch `ProjError` to handle them all, or a subtype to handle one
## kind of failure. Arguments this package itself refuses (arrays of different
## lengths, objects of two contexts, a grid directory that does not exist)
## raise `ValueError`. Nothing here raises a `Defect` for bad input. Using a
## default or moved-from `ProjContext`, `Crs` or `Transformer` (see `isNil`)
## is a programming error and raises `AssertionDefect`, with `-d:danger`
## too. An empty (default or moved-from) `Crs` has exceptions: `newTransformer`
## raises `ValueError` for it, as source or target; `$` gives "(empty Crs)";
## `==` and `isEquivalentTo` accept it.
## `ProjThreadError` is raised by any call that uses an object on another
## thread than the one that made its context.

type
  ProjError* = object of CatchableError
    ## A failure PROJ reported. `msg` holds PROJ's own message, with what was
    ## asked for.
    code*: int
      ## PROJ's error number (`proj_context_errno`, `proj_errno`),
      ## 0 when PROJ gave none. 1024-2047: a definition or operation
      ## that cannot be set up; 2048-4095: a coordinate that cannot
      ## be transformed; 4096 and above: other errors.

  ProjDefinitionError* = object of ProjError
    ## PROJ could not read the text, it describes something other than a CRS,
    ## or it matches only part of the CRS name and has no exact match.

  ProjOperationError* = object of ProjError
    ## No coordinate operation could be set up between two CRS (or none that
    ## meets the options asked for, such as `onlyBest`).

  ProjTransformError* = object of ProjError
    ## A coordinate that could not be transformed: outside the area of the
    ## projection or of a grid, not a number, or with no operation for it.

  ProjThreadError* = object of ProjError
    ## A context, CRS or transformer used on another thread than the one that
    ## made the context. Each thread needs its own (`newProjContext`).

  ProjAxisError* = object of ProjError
    ## A transformer refused because a CRS's coordinates, put in this
    ## package's order, would not be east, north (and up) in degrees or the
    ## CRS's own linear unit: a south- or west-oriented projected CRS, one that
    ## states east, north but has a negative scale factor, or a geographic CRS
    ## in grads. See `newTransformer`'s `allowOtherAxes`.
