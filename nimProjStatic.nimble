# Package

version       = "0.1.0"
author        = "Joshua Fenner"
description   = "PROJ coordinate transformations, statically linked with its EPSG database embedded"
license       = "MIT"
srcDir        = "src"


# Dependencies

requires "nim >= 2.2.0"


# Tasks

task buildNative, "Build PROJ for this machine into build/ now (compiling does it by itself)":
  exec "sh src/nimProjStatic/native/build.sh"
