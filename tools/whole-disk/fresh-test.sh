#!/bin/bash
# Fresh whole-disk installation, proven on disk images without a Mac:
# the Recovery planner's checks, then the planner and the disk stage
# (aurora-fresh-install built for tests) replayed on the J473's factory table.
#   fresh-test.sh OUT [GPT]   (GPT: j473, the default, or a file with LBA 1-5)
# Needs docker (swift:6.2), python3, sfdisk and mkfs.vfat. OUT holds the
# binaries and the sparse images (251 GB apparent each, a few MB used).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
rec=$here/../../macOS/Recovery
out=$(mkdir -p "$1" && cd "$1" && pwd)
gpt=${2:-j473}
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$rec":/src:ro -v "$out":/out -w /src swift:6.2 bash -c '
set -e
s="Sources/MacOSRemoval.swift Sources/FreshWholeDisk.swift"
e=Sources/EnrollmentGate.swift
swiftc $s Tests/FreshWholeDiskCheck.swift -o /out/fresh-check && /out/fresh-check
swiftc $s Tests/MacOSRemovalCheck.swift -o /out/removal-check && /out/removal-check
swiftc -O -parse-as-library -static-stdlib $s Tools/FreshWholeDiskTool.swift -o /out/fresh-whole-disk-tool
swiftc -O -parse-as-library -static-stdlib -D FRESH_WHOLE_DISK_TEST $s $e Sources/FreshWholeDiskInstall.swift Tools/FreshWholeDiskInstallTool.swift -o /out/aurora-fresh-install-test
clang -c -O1 -Wall -Wextra -Werror Tests/Linux/shim.c -o /out/startup-shim.o
stage2="Sources/Account/RecoveryDigest.swift Sources/RestoreImageKey.swift Tests/Linux/RestoreImageKeyAgreement.swift Sources/RestoreImageMember.swift Sources/RestoreImageDirectory.swift Sources/RestoreImageStream.swift Sources/RestoreImageArchive.swift Sources/RestoreImageResourceFork.swift Sources/RestoreImageStubPlan.swift Sources/RestoreImageStubFiles.swift"
fresh="$s $e Sources/FreshWholeDiskInstall.swift Sources/FreshStartupContainer.swift Sources/FreshStartupFiles.swift Sources/RestoreImageSource.swift Sources/FreshStartupInstall.swift Sources/FreshFirstOwner.swift"
swiftc -O -parse-as-library -static-stdlib -D FRESH_WHOLE_DISK_TEST -I Tests/Linux -I Compression/include $fresh $stage2 Tools/FreshStartupTool.swift /out/startup-shim.o -Xlinker -l:libcrypto.so.3 -o /out/aurora-fresh-startup-test
payload="$fresh $stage2 Sources/Account/AuraStage1.swift Sources/FreshPayload.swift Sources/FreshPayloadInstall.swift"
swiftc -O -parse-as-library -static-stdlib -I Tests/Linux -I Compression/include $payload Tests/FreshPayloadCheck.swift /out/startup-shim.o -Xlinker -l:libcrypto.so.3 -o /out/fresh-payload-check && /out/fresh-payload-check
swiftc -O -parse-as-library -static-stdlib -D FRESH_WHOLE_DISK_TEST -I Tests/Linux -I Compression/include $payload Tools/FreshPayloadTool.swift /out/startup-shim.o -Xlinker -l:libcrypto.so.3 -o /out/aurora-fresh-payload-test
swiftc -O -parse-as-library -static-stdlib -D FRESH_WHOLE_DISK_TEST -I Tests/Linux -I Compression/include $payload Sources/FreshOwner.swift Tools/FreshFirstOwnerTool.swift /out/startup-shim.o -Xlinker -l:libcrypto.so.3 -o /out/aurora-fresh-owner-test'
python3 -I "$here/fresh-image-test.py" "$out/fresh-whole-disk-tool" "$gpt" "$out/img"
rm -rf "$out/img"
python3 -I "$here/fresh-install-test.py" "$out/aurora-fresh-install-test" "$gpt" "$out/inst"
rm -rf "$out/inst"
python3 -I "$here/fresh-startup-test.py" "$out/aurora-fresh-startup-test" "$out/aurora-fresh-install-test" "$out/aurora-fresh-owner-test" "$out/startup"
rm -rf "$out/startup"
python3 -I "$here/fresh-payload-test.py" "$out/aurora-fresh-payload-test" "$out/aurora-fresh-startup-test" "$out/aurora-fresh-install-test" "$out/aurora-fresh-owner-test" "$out/payload"
rm -rf "$out/payload"
