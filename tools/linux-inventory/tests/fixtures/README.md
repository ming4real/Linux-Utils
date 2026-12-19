# Synthetic regression inputs

`overlay-mountinfo.txt` models the persistent and tmpfs overlay pattern seen in
the embedded reference runs. It adds nested overlay backing, multiple lower
directories, an escaped colon and an escaped mount path. Device names, paths
and mount IDs in this file are fabricated. The test suite also builds synthetic
package, device-tree, RAUC, systemd and build-host inputs in temporary
directories. Original customer archives are optional private replay inputs.
