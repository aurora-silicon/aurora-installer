"""Runnable Linux tests covering real aurora-installer provenance source invariants.

Swift targets (RecoveryAccountCore, AuroraAppleInstallerTrustCore,
AuroraRecovery, AuroraAppleInstallerApp) are compiled and tested by Xcode/SwiftPM
on macOS CI rather than modelled in Python here.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TRUSTED_ORIGIN = "native-vendor-firmware-v1"


class VendorFirmwareRealCodeTests(unittest.TestCase):
    def test_swift_provenance_and_auth_sources_present_and_zero_ui_in_trustcore(self):
        """Verifies real Swift source modules exist with required security
        invariants and zero UI code inside TrustCore/RecoveryAccountCore."""
        prov_src = (
            REPO_ROOT / "macOS/Recovery/Sources/Account/VendorFirmwareProvenance.swift"
        ).read_text(encoding="utf-8")
        export_src = (
            REPO_ROOT / "macOS/Recovery/Sources/RecoveryVendorFirmwareExport.swift"
        ).read_text(encoding="utf-8")
        vendor_src = (
            REPO_ROOT / "macOS/Sources/AuroraAppleInstaller/NativeVendorFirmware.swift"
        ).read_text(encoding="utf-8")
        recovery_inst_src = (
            REPO_ROOT / "macOS/Sources/AuroraAppleInstaller/NativeRecoveryInstallation.swift"
        ).read_text(encoding="utf-8")
        actions_src = (
            REPO_ROOT / "macOS/Recovery/Sources/RecoveryActions.swift"
        ).read_text(encoding="utf-8")
        baseline_src = (
            REPO_ROOT / "macOS/Recovery/Sources/RecoveryBaseline.swift"
        ).read_text(encoding="utf-8")
        helper_server_src = (
            REPO_ROOT / "macOS/Sources/AuroraAppleInstaller/ClosedEngineHelperServer.swift"
        ).read_text(encoding="utf-8")
        handoff_ui_src = (
            REPO_ROOT / "macOS/Sources/AuroraAppleInstallerApp/Screens/RecoveryHandoffView.swift"
        ).read_text(encoding="utf-8")
        recovery_ui_src = (
            REPO_ROOT / "macOS/Recovery/Sources/InstallerView.swift"
        ).read_text(encoding="utf-8")
        rollout_doc = (REPO_ROOT / "docs/vendorfw-trusted-pin-rollout.md").read_text(
            encoding="utf-8"
        )

        # TrustCore / Account core MUST contain zero UI imports.
        for src in (prov_src, helper_server_src):
            self.assertNotIn("import SwiftUI", src)
            self.assertNotIn("import AppKit", src)

        # Strict provenance constants, duplicate-key parser, shared lstat helper,
        # digest-only owner report (no non-existent CLI flag), and no dead machineUnitID field.
        self.assertIn(f'trustedOrigin = "{TRUSTED_ORIGIN}"', prov_src)
        self.assertIn("enum StrictJSONScanner", prov_src)
        self.assertIn("case duplicateKey", prov_src)
        self.assertIn("O_NOFOLLOW", prov_src)
        self.assertIn("static func readOptionalFile(", prov_src)
        self.assertIn("ENOENT", prov_src)
        self.assertIn("check this Mac's firmware files", prov_src)
        self.assertNotIn("vendorfw-sha256", prov_src)
        self.assertNotIn("linuxPinCommand", prov_src)
        self.assertNotIn("<kver>", prov_src)
        for src in (prov_src, vendor_src, recovery_inst_src, actions_src):
            self.assertNotIn("machineUnitID", src)

        # NativeVendorFirmware shares assemble(_:) and hashes archives.cpio BEFORE ESP write.
        self.assertIn("static func assemble(", vendor_src)
        self.assertIn("let extractedFirmware = NativeStubFileIdentity(", vendor_src)
        self.assertLess(
            vendor_src.index("let extractedFirmware = NativeStubFileIdentity("),
            vendor_src.index("var published: [String: Data] = ["),
        )
        self.assertIn("vendorFirmwareProvenance", recovery_inst_src)
        self.assertIn("vendorFirmwareCommitment", recovery_inst_src)

        # RecoveryVendorFirmwareExport requires authenticateOwner and NEVER calls
        # enrollment/boot/mount-rw tools directly (check non-comment code lines).
        export_code = "\n".join(
            line for line in export_src.splitlines() if not line.lstrip().startswith("//")
        )
        self.assertIn("authenticateOwner:", export_code)
        self.assertIn("static func restore(", export_code)
        self.assertIn("turns its radios off on a signed boot", export_code)
        self.assertIn("until the pin is moved", export_code)
        for forbidden in ("kmutil", "bputil", "bless", "/sbin/mount"):
            self.assertNotIn(forbidden, export_code)

        # RecoveryBaseline keeps Stage 2 mandatory in restore(...) and adds separate
        # vendorfw-only restoreVendorFirmware(...).
        self.assertIn("let required = Set([stage2Path] + vendorPaths)", baseline_src)
        self.assertIn("static func restoreVendorFirmware(", baseline_src)

        # aura vendorfw-digest and aura vendorfw-restore BOTH dispatch BEFORE
        # /sbin/mount -u -w inside RecoveryActions.cli; install() verifies baseline
        # BEFORE mounting rw or running kmutil enroll.
        cli_src = actions_src[actions_src.index("static func cli(_ arguments: [String]) throws"):]
        self.assertLess(
            cli_src.index('if arguments.first == "vendorfw-digest"'),
            cli_src.index('try run("/sbin/mount", ["-u", "-w", volume.path])'),
        )
        self.assertLess(
            cli_src.index('if arguments.first == "vendorfw-restore"'),
            cli_src.index('try run("/sbin/mount", ["-u", "-w", volume.path])'),
        )
        install_src = actions_src[
            actions_src.index("static func install("):actions_src.index("static func installed()")
        ]
        self.assertLess(
            install_src.rindex("VendorFirmwareProvenance.verifyBaseline("),
            install_src.index('try run("/sbin/mount", ["-u", "-w", volume.path])'),
        )
        self.assertLess(
            install_src.rindex("VendorFirmwareProvenance.verifyBaseline("),
            install_src.index("enroll:"),
        )
        self.assertIn("VendorFirmwareProvenance.readOptionalFile(", actions_src)
        self.assertNotIn("verifiedVendorFirmwareSummary", actions_src)

        # Unauthenticated Recovery GUI digest button/sheet MUST NOT exist;
        # macOS handoff UI shows the verified digest report.
        self.assertIn("formattedOwnerReport", handoff_ui_src)
        self.assertNotIn("formattedOwnerReport", recovery_ui_src)
        self.assertNotIn("vendorFirmwareDigest", recovery_ui_src)

        # Documentation covers what is recorded, where, and the two Recovery commands.
        rollout_flat = " ".join(rollout_doc.split())
        self.assertIn("aura vendorfw-digest", rollout_flat)
        self.assertIn("aura vendorfw-restore", rollout_flat)
        self.assertIn("turns its radios off on a signed boot until the pin is moved", rollout_flat)
        self.assertNotIn("vendorfw-sha256", rollout_doc)
        self.assertNotIn("<kver>", rollout_doc)
        self.assertNotIn("password zeroing", rollout_doc.lower())


if __name__ == "__main__":
    unittest.main()
