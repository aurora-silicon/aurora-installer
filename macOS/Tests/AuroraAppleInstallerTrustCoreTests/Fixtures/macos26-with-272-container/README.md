# Cross-version macOS 26 / 27 `diskutil` plist fixtures

Synthetic XML property-list fixtures modeling a MacBook Neo (`Mac17,5`, `apple,j700`) running macOS 26.7.5 (`25G450`, container `disk4` on `disk0s2`) with a 6.0 GB macOS 27.2 (`26B123`) Aurora stub container (`disk0s3`), EFI (`disk0s4`), Boot (`disk0s5`), Root (`disk0s6`), and Recovery (`disk0s7`).

Derived from empirical macOS 26.2 (`25C56`), macOS 27.0 (`26A428`), and macOS 27.2.1 (`26B131`) `diskutil` plist schemas captured during installer validation; no data from Apple binaries or proprietary firmware. Not tainted.

Variants compare how macOS 27 (`apfs-list-27-baseline.plist`, `apfs-volumegroups-27-baseline.plist`) and macOS 26 (`apfs-list-26-*.plist`, `apfs-volumegroups-26-*.plist`) can describe a 27.2 container:

- `apfs-list-26-unnamed-update.plist`: `Fusion=false`, missing `Name` on the 27.2 stub `Update` volume and empty `Name` on macOS `Update`.
- `apfs-list-26-missing-roles.plist`: missing `Roles` array on a volume of the 27.2 stub container.
- `apfs-list-26-missing-volumes.plist`: missing `Volumes` array on the 27.2 stub container.
- `apfs-list-26-empty-volumes.plist`: empty `Volumes: []` on a 27.2 container that holds 1.5 GB of used space.
- `apfs-list-26-external-missing-stores.plist`: unrelated external container `disk9` missing `PhysicalStores`.
- `apfs-volumegroups-26-malformed-stub.plist`: 27.2 stub volume group entry missing `Volumes`.
- `apfs-volumegroups-26-unpinned-external.plist`: malformed external container entry in `listVolumeGroups` missing `APFSContainerUUID`.
- `apfs-volumegroups-26-duplicate-pollutes-later.plist`: malformed non-root container claiming the running macOS `System` volume UUID before failing on a second group.
