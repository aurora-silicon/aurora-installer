"""Offline HTTP response cache publication tests."""
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "conformance.py"
spec = importlib.util.spec_from_file_location("conformance_response_cache", SCRIPT)
conformance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(conformance)


class ResponseCacheTests(unittest.TestCase):
    def test_failed_cache_write_does_not_poison_retry(self):
        self.check_short_write_raises_or_returns(raises=True)

    def test_short_cache_write_return_does_not_poison_retry(self):
        self.check_short_write_raises_or_returns(raises=False)

    def check_short_write_raises_or_returns(self, raises):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            data = b"complete synthetic response"
            real_open = io.open

            class ShortWrite:
                def __init__(self, file):
                    self.file = file

                def __getattr__(self, name):
                    return getattr(self.file, name)

                def __enter__(self):
                    self.file.__enter__()
                    return self

                def __exit__(self, *args):
                    return self.file.__exit__(*args)

                def write(self, value):
                    count = self.file.write(value[:4])
                    self.file.flush()
                    if raises:
                        raise OSError("synthetic short cache write")
                    return count

            def failing_open(*args, **kwargs):
                stream = real_open(*args, **kwargs)
                mode = args[1] if len(args) > 1 else kwargs.get("mode", "r")
                return ShortWrite(stream) if "w" in mode else stream

            response = lambda *_args, **_kwargs: io.BytesIO(data)
            with mock.patch.object(conformance, "urlopen", side_effect=response) as network:
                with mock.patch.object(io, "open", side_effect=failing_open):
                    with self.assertRaisesRegex(OSError, "short cache write"):
                        conformance.fetch("https://example.invalid/fetch", cache)
                after_failure = list(cache.iterdir())
                self.assertEqual(conformance.fetch("https://example.invalid/fetch", cache), data)
                self.assertFalse(after_failure, "partial cache entry survived failure")
                self.assertEqual(network.call_count, 2)
                self.assertEqual(conformance.fetch("https://example.invalid/fetch", cache), data)
                self.assertEqual(network.call_count, 2)
                entries = list(cache.iterdir())
                self.assertEqual(len(entries), 1)
                self.assertEqual(entries[0].read_bytes(), data)

    def test_transport_failure_preserves_previous_cache_entry(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            first = "https://example.invalid/good"
            second = "https://example.invalid/offline"
            with mock.patch.object(conformance, "urlopen", side_effect=[
                    io.BytesIO(b"good"), OSError("synthetic transport error")]) as network:
                self.assertEqual(conformance.fetch(first, cache), b"good")
                before = {path.name: path.read_bytes() for path in cache.iterdir()}
                with self.assertRaisesRegex(OSError, "synthetic transport error"):
                    conformance.fetch(second, cache)
                self.assertEqual(conformance.fetch(first, cache), b"good")
                self.assertEqual(network.call_count, 2)
                self.assertEqual({path.name: path.read_bytes() for path in cache.iterdir()}, before)

    def test_distinct_range_requests_are_cached_independently(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            url = "https://example.invalid/object"
            with mock.patch.object(conformance, "urlopen", side_effect=[io.BytesIO(b"a"), io.BytesIO(b"b")]) as network:
                for _ in range(2):
                    self.assertEqual(conformance.fetch(url, cache, {"Range": "bytes=0-0"}), b"a")
                    self.assertEqual(conformance.fetch(url, cache, {"Range": "bytes=1-1"}), b"b")
                self.assertEqual(network.call_count, 2)


if __name__ == "__main__":
    unittest.main()
