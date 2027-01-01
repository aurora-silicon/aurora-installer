"""The radio recipe generator must not walk or hash a board's files twice."""
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import radio_firmware_recipes as radio


class RadioRecipeScanTests(unittest.TestCase):
    def test_recipe_failure_still_propagates_and_releases_file_records(self):
        image = object.__new__(radio.RadioImage)
        image.board_files = mock.Mock(return_value=[{"name": "synthetic"}])
        def fail_after_read(board, _identity):
            self.assertEqual(image.recipe_files(board), [{"name": "synthetic"}])
            raise radio.common.RecipeError("synthetic failure")

        image.recipe = mock.Mock(side_effect=fail_after_read)
        with self.assertRaisesRegex(radio.common.RecipeError, "synthetic failure"):
            image.radio_recipe("testboard", {})
        image.board_files.assert_called_once_with("testboard")
        self.assertNotIn("recipe_files", vars(image))

    def test_generator_scans_each_board_once_without_changing_recipe(self):
        url = "https://example.invalid/UniversalMac_27.2_26B123_Restore.ipsw"
        identity = {"sha256": "synthetic-image"}
        boards = {"j123ap": "testboard", "j124ap": "missing", "j125ap": "testboard"}
        records = [{"name": "synthetic", "storage": [{"sha256": "synthetic-digest"}]}]
        image = object.__new__(radio.RadioImage)
        image.member = "Synthetic.aea"
        image.size = 1234
        image.identity = mock.Mock(return_value=identity)
        image.wifi_boards = mock.Mock(return_value=boards)
        image.board_files = mock.Mock(side_effect=lambda board: records if board == "testboard" else [])

        # Keep the actual radio_recipe/_main wiring, mocking only the shared
        # range recipe assembler (which normally needs real restore media).
        def assemble(board, observed_identity):
            self.assertEqual(observed_identity, identity)
            return {"board": board, "files": image.recipe_files(board)}

        image.recipe = mock.Mock(side_effect=assemble)
        upgrade = types.ModuleType("aurora_speaker_upgrade")
        upgrade.aea_ro = upgrade.apfs_ro = mock.Mock()
        asahi = types.ModuleType("asahi_firmware")
        asahi.adt = asahi.img4 = mock.Mock()
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "recipes"
            with mock.patch.dict(sys.modules, {"aurora_speaker_upgrade": upgrade,
                                               "asahi_firmware": asahi}), mock.patch.object(
                    sys, "path", sys.path.copy()), mock.patch.object(
                    radio.common, "_AEA", None), mock.patch.object(
                    radio, "policy_images", return_value=[(url, None)]), mock.patch.object(
                    radio, "RadioImage", return_value=image), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(radio.main(["--speakerguardd", "unused", "--output", str(output),
                                             "26B123=unused"]), 0)
            expected = radio.common.encode({"board": "testboard", "files": records})
            self.assertEqual((output / "26B123-testboard.json").read_bytes(), expected)
            self.assertFalse((output / "26B123-missing.json").exists())
            row, = json.loads((output / "index.json").read_text())["images"]
            self.assertEqual(row["boards"], {"j123ap": "testboard", "j125ap": "testboard"})
            self.assertEqual(row["recipes"], {"testboard": radio.common.sha(expected)})
        image.recipe.assert_called_once_with("testboard", identity)
        self.assertEqual(image.board_files.call_args_list,
                         [mock.call("missing"), mock.call("testboard")])
        self.assertNotIn("recipe_files", vars(image))


if __name__ == "__main__":
    unittest.main()
