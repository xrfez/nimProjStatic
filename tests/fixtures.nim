# Shared by the tests: where the test data is.

import std/os

const sourceTestsDir = currentSourcePath().parentDir

# This directory; NIMPROJSTATIC_TESTS_DIR overrides it for test programs run
# on another machine than the one that built them.
let testsDir* =
  if existsEnv("NIMPROJSTATIC_TESTS_DIR"):
    getEnv("NIMPROJSTATIC_TESTS_DIR")
  else:
    sourceTestsDir

let gridDir* = testsDir / "data" / "grids" # holds us_noaa_conus.tif

func metres*(usFeet: float): float =
  ## US survey feet to metres.
  usFeet * 1200.0 / 3937.0
