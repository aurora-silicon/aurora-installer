# SPDX-License-Identifier: MIT
import pathlib, sys, tarfile, tempfile, os.path

from .archive import ArchiveError, extract_archive

from .core import FWPackage, FWPackageBusy, FWPackageConflict
from .img4 import IM4PError
from .asmedia import ASMediaError
from .wifi import WiFiFWCollection
from .bluetooth import BluetoothFWCollection
from .multitouch import MultitouchFWCollection
from .kiwi import touchscreen_files
from .kernel import KernelFWCollection
from .isp import ISPFWCollection
from .als import AlsFWCollection
from .bluetooth_cal import BluetoothCalFWCollection
from .display_cal import DisplayCalFWCollection
from .audio_tuning import AudioTuningFWCollection
from .centauri import CentauriFWCollection

def collect_firmware(source, raw_fw, pkg):
    with tempfile.TemporaryDirectory() as tmpdir:
        tmpdir = pathlib.Path(tmpdir)
        extract_archive(raw_fw, tmpdir)

        col = WiFiFWCollection(str(tmpdir.joinpath("firmware", "wifi")))
        pkg.add_files(sorted(col.files()))

        bluetooth = tmpdir.joinpath("firmware", "bluetooth")
        centauri_files = None
        try:
            col = BluetoothFWCollection(str(bluetooth))
        except FileNotFoundError as error:
            if error.filename != str(bluetooth):
                raise
            # N1's personalized FTAB serves both radios. Native fallback
            # archives need not contain an empty Broadcom Bluetooth directory.
            # Do not relax the existing failure for a present name or an
            # archive without a usable N1 image and ticket.
            try:
                bluetooth.lstat()
            except FileNotFoundError:
                pass
            else:
                raise
            centauri_files = CentauriFWCollection(str(tmpdir.joinpath("centauri"))).files()
            if not centauri_files:
                raise
        else:
            pkg.add_files(sorted(col.files()))

        col = MultitouchFWCollection(str(tmpdir.joinpath("fud_firmware")))
        pkg.add_files(sorted(col.files()))

        pkg.add_files(touchscreen_files(tmpdir))

        col = ISPFWCollection(str(tmpdir))
        pkg.add_files(sorted(col.files()))

        col = AlsFWCollection(str(tmpdir))
        pkg.add_files(sorted(col.files()))

        col = BluetoothCalFWCollection(str(tmpdir.joinpath("com.apple.factorydata")))
        pkg.add_files(sorted(col.files()))

        col = DisplayCalFWCollection(str(tmpdir))
        pkg.add_files(sorted(col.files()))

        col = AudioTuningFWCollection(str(tmpdir))
        pkg.add_files(sorted(col.files()))

        if centauri_files is None:
            centauri_files = CentauriFWCollection(str(tmpdir.joinpath("centauri"))).files()
        pkg.add_files(sorted(centauri_files))

    col = KernelFWCollection(str(source))
    pkg.add_files(sorted(col.files()))

def update_firmware(source, dest):
    # Look at the source before anything is created in dest, and publish the
    # package only when all of it was built (FWPackage renames on close):
    # a run that fails leaves the package dest already holds.
    raw_fw = source.joinpath("all_firmware.tar.gz")
    if not raw_fw.is_file():
        raise FileNotFoundError(f"Could not find {raw_fw}")

    with FWPackage(dest) as pkg:
        collect_firmware(source, raw_fw, pkg)

def main():
    import argparse
    import logging
    logging.basicConfig()

    parser = argparse.ArgumentParser(description='Update vendor firmware tarball')
    parser.add_argument('source', metavar='SOURCE', type=pathlib.Path,
                        help='path containing raw firmware')
    parser.add_argument('dest', metavar='DEST', type=pathlib.Path,
                        help='output path for vendor firmware')
    
    args = parser.parse_args()

    try:
        update_firmware(args.source, args.dest)
    except (OSError, tarfile.TarError, ArchiveError, IM4PError, ASMediaError,
            FWPackageBusy, FWPackageConflict) as e:
        print(f"asahi-fwextract: {e}", file=sys.stderr)
        sys.exit(1)

if __name__ == "__main__":
    main()
