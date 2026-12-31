# SPDX-License-Identifier: MIT
import logging, struct
from .core import FWFile

log = logging.getLogger("asahi_firmware.asmedia")

MAGIC = b"2214A_RCFG"

class ASMediaError(ValueError):
    """The required controller firmware is missing or malformed."""

def extract_asmedia(kernel):
    try:
        off = kernel.index(MAGIC)
    except ValueError:
        raise ASMediaError("Could not find ASMedia firmware") from None

    start = off + 0x33
    if start > len(kernel):
        raise ASMediaError("Truncated ASMedia firmware header")
    size = struct.unpack_from("<I", kernel, off + 0x2f)[0]
    if size != 0x18000:
        raise ASMediaError(f"Unexpected ASMedia firmware size {size:#x}")

    # Python slicing silently returns a short payload at EOF. Never publish
    # a partial controller image, matching the native reader's bounded span.
    if size > len(kernel) - start:
        raise ASMediaError("Truncated ASMedia firmware payload")
    data = kernel[start:start + size]

    yield FWFile("asmedia/asm2214a-apple.bin", data)
