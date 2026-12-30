## Area and perimeter of geodesic rings on the CRS's ellipsoid.
##
## Seen to fail with a zero result, signed area returned as-is, and with each
## of the length, minimum-vertex, closing-point, point and CRS checks removed
## in turn. Using 1/inverseFlattening for a sphere breaks the spherical octant.
## The derived CRS message check fails with "count" in place of "may count".

import std/[math, strutils, unittest]
import nimProjStatic

suite "geodesicArea":
  let ctx = newProjContext()
  let wgs = ctx.newCrs("EPSG:4326")

  test "Antarctica from geodesic.h, across the antimeridian and around the South Pole":
    let lon = [
      -74.0, -102, -102, -131, -163, 163, 172, 140, 113, 88, 59, 25, -4, -14, -33, -46,
      -61,
    ]
    let lat = [
      -72.9, -71.9, -74.9, -74.3, -77.5, -77.4, -71.7, -65.9, -65.7, -66.6, -66.9,
      -69.8, -70.0, -71.0, -77.3, -77.9, -74.7,
    ]
    let ring = wgs.geodesicArea(lon, lat)
    check abs(ring.area - 13_376_856_682_207.375) < 1
    check abs(ring.perimeter - 14_710_425.40697364) < 0.001

  test "North Pole, both directions, with or without the closing vertex":
    let ring = wgs.geodesicArea([0.0, 90, 180, -90], [89.0, 89, 89, 89])
    let reversed = wgs.geodesicArea([0.0, -90, 180, 90], [89.0, 89, 89, 89])
    let closed = wgs.geodesicArea([0.0, 90, 180, -90, 0], [89.0, 89, 89, 89, 89])
    check abs(ring.area - 24_952_305_678.0) < 1
    check abs(ring.perimeter - 631_819.87452801) < 0.001
    check abs(reversed.area - ring.area) < 1
    check abs(reversed.perimeter - ring.perimeter) < 0.001
    check closed == ring

  test "an equatorial one-degree cell and the antimeridian":
    let lat = [-0.5, -0.5, 0.5, 0.5]
    let ring = wgs.geodesicArea([0.0, 1, 1, 0], lat)
    let across = wgs.geodesicArea([179.5, -179.5, -179.5, 179.5], lat)
    let shifted = wgs.geodesicArea([539.5, 180.5, 180.5, 539.5], lat)
    # Integrate a²(1-e²) cos(phi)/(1-e² sin²(phi))² between the parallels.
    # Geodesic top and bottom edges bow outward, adding about 314,500 m².
    let a = 6_378_137.0
    let f = 1 / 298.257223563
    let e2 = f * (2 - f)
    let e = sqrt(e2)
    let s = sin(degToRad(0.5))
    let zone =
      degToRad(1.0) * a * a * (1 - e2) * (s / (1 - e2 * s * s) + arctanh(e * s) / e)
    check ring.area - zone in 314_000.0 .. 315_000.0
    check abs(across.area - ring.area) < 0.01
    check abs(across.perimeter - ring.perimeter) < 0.001
    check shifted == across

  test "an octant on the CRS's own sphere, with opposite winding":
    let mars = ctx.newCrs("IAU_2015:49900")
    let radius = 3_396_190.0
    let ring = mars.geodesicArea(@[0.0, 90, 0], @[90.0, 0, 0])
    check abs(ring.area - PI * radius * radius / 2) < 0.01
    check abs(ring.perimeter - 3 * PI * radius / 2) < 0.001

  test "geographic 3D, compound and bound CRS":
    let lon = [0.0, 90, 0]
    let lat = [0.0, 0, 90]
    let reference = wgs.geodesicArea(lon, lat)
    for definition in ["EPSG:4979", "EPSG:4326+5773"]:
      check ctx.newCrs(definition).geodesicArea(lon, lat) == reference
    let bound = ctx.newCrs("+proj=longlat +ellps=intl +towgs84=1,2,3 +type=crs")
    let base = ctx.newCrs("+proj=longlat +ellps=intl +type=crs")
    check bound.geodesicArea(lon, lat) == base.geodesicArea(lon, lat)

  test "different array lengths":
    # A longer latitude array keeps this probe in bounds with the check removed.
    expect ValueError:
      discard wgs.geodesicArea([0.0, 1, 0], [0.0, 0, 1, 1])

  test "fewer than three vertices":
    expect ValueError:
      discard wgs.geodesicArea([], [])
    expect ValueError:
      discard wgs.geodesicArea([0.0], [0.0])
    expect ValueError:
      discard wgs.geodesicArea([0.0, 180], [0.0, 0])
    expect ValueError:
      discard wgs.geodesicArea([0.0, 1, 0], [0.0, 0, 0])

  test "invalid longitude or latitude, including at the end of a ring":
    for bad in [
      Coord(x: NaN, y: 1),
      Coord(x: 0, y: NaN),
      Coord(x: Inf, y: 1),
      Coord(x: 0, y: Inf),
      Coord(x: 0, y: -91),
      Coord(x: 0, y: 91),
    ]:
      checkpoint $bad
      expect ValueError:
        discard wgs.geodesicArea([0.0, 1, bad.x], [0.0, 0, bad.y])

  test "projected, geocentric, derived and planetocentric CRS":
    for (definition, reason) in [
      ("EPSG:32614", "needs a geographic CRS"),
      ("EPSG:4978", "needs a geographic CRS"),
      (
        "+proj=ob_tran +o_proj=longlat +o_lat_p=30 +o_lon_p=10 +datum=WGS84 +type=crs",
        "it is derived, and its angles may count on a turned ellipsoid (a rotated pole)",
      ),
      ("IAU_2015:49902", "planetocentric"),
    ]:
      checkpoint definition
      var message = ""
      try:
        discard ctx.newCrs(definition).geodesicArea([0.0, 1, 0], [0.0, 0, 1])
      except ValueError as e:
        message = e.msg
      check message.startsWith("geodesicArea needs a geographic CRS")
      check reason in message
