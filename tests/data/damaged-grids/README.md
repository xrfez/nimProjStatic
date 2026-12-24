# Truncated GeoTIFF

`us_nga_egm96_15.tif` is PROJ 9.9.0's
`data/tests/egm96_15_uncompressed_truncated.tif` (956 bytes), renamed to the
grid name used by EPSG:9707 in PROJ's database. The fixture is distributed under
PROJ's MIT license. Its TIFF metadata credits public-domain work by NGA.

`single-strip/us_nga_egm96_15.tif` is PROJ 9.9.0's
`data/tests/test_vgrid_single_strip_truncated.tif` (550 bytes), renamed for the
same grid lookup and distributed under PROJ's MIT license.

Both end before their strips do, so each is refused when it is opened and counts as a
missing grid. `tests/tdamagedgrid.nim` also fills the single-strip one up to its full
length with zeros and marks it as deflate: a file of the right length that cannot be read.
