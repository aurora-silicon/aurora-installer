# SPDX-License-Identifier: MIT
import os
import sys
try:
    from . import asn1
except ImportError:
    import asn1
from ctypes import *

__all__ = ["img4p_extract_compressed", "img4p_extract", "IM4PError",
           "MAX_RAW_SIZE"]

# The payloads read here are a macOS kernelcache (120 MiB uncompressed, 32 MiB
# compressed, for a 2024 MacBook Pro) and the multitouch firmware plist. The
# uncompressed size comes from the file and sizes the output buffer, so it is
# bounded, with room for kernels to grow.
MAX_RAW_SIZE = 512 << 20

class IM4PError(ValueError):
    """Not an IM4P this reader understands."""

def check_raw_size(raw_size):
    # A compressed payload holds at least one byte: nothing compresses an
    # empty one (the reference lzfse encoder cannot even produce it), and a
    # size of 0 would accept any compressed data without decoding a byte.
    if not isinstance(raw_size, int) or isinstance(raw_size, bool) \
            or not 1 <= raw_size <= MAX_RAW_SIZE:
        raise IM4PError(f"IM4P uncompressed size {raw_size!r} is not in 1..{MAX_RAW_SIZE}")

def check_decoded(dest, decoded, raw_size):
    """lzfse_decode_buffer and compression_decode_buffer stop at dst_size
    and return it, also when the stream holds more. The buffer is one byte
    larger than raw_size, so a stream that decodes to more than raw_size
    fills it and is refused rather than cut to the expected size."""
    if decoded != raw_size:
        more = " or more" if decoded > raw_size else ""
        raise IM4PError(f"IM4P payload decompressed to {decoded}{more} bytes, not {raw_size}")
    return dest.raw[:raw_size]

def decode_lzfse_liblzfse(cdata, raw_size):
    check_raw_size(raw_size)
    # Use the same explicit library as the APFS and AEA readers on hosts
    # without a system liblzfse package. Never fall back from an explicit path.
    library = os.environ.get("AURORA_LZFSE_LIB")
    if library and os.geteuid() != 0:
        if not os.path.isabs(library):
            raise IM4PError("AURORA_LZFSE_LIB must be an absolute path")
        lzfse = CDLL(library)
    else:
        try:
            lzfse = CDLL("liblzfse.so.1")
        except OSError:
            lzfse = CDLL("liblzfse.so")

    # size_t lzfse_decode_buffer(uint8_t *dst, size_t dst_size,
    #     const uint8_t *src, size_t src_size, void *scratch);
    decode = lzfse.lzfse_decode_buffer
    decode.argtypes = [c_char_p, c_size_t, c_char_p, c_size_t, c_void_p]
    decode.restype = c_size_t

    cdata = bytes(cdata)
    dest = create_string_buffer(raw_size + 1)
    decoded = decode(dest, raw_size + 1, cdata, len(cdata), None)
    return check_decoded(dest, decoded, raw_size)

def decode_lzfse_darwin(cdata, raw_size):
    check_raw_size(raw_size)
    compression = CDLL("libcompression.dylib")

    # size_t compression_decode_buffer(uint8_t *dst, size_t dst_size,
    #     const uint8_t *src, size_t src_size, void *scratch, int algorithm);
    decode = compression.compression_decode_buffer
    decode.argtypes = [c_char_p, c_size_t, c_char_p, c_size_t, c_void_p, c_int]
    decode.restype = c_size_t

    cdata = bytes(cdata)
    dest = create_string_buffer(raw_size + 1)
    COMPRESSION_LZFSE = 0x801
    decoded = decode(dest, raw_size + 1, cdata, len(cdata), None, COMPRESSION_LZFSE)
    return check_decoded(dest, decoded, raw_size)

if sys.platform == 'darwin':
    decode_lzfse = decode_lzfse_darwin
else:
    decode_lzfse = decode_lzfse_liblzfse

IA5STRING = asn1.Tag(asn1.Numbers.IA5String, asn1.Types.Primitive, 0)
OCTETSTRING = asn1.Tag(asn1.Numbers.OctetString, asn1.Types.Primitive, 0)
INTEGER = asn1.Tag(asn1.Numbers.Integer, asn1.Types.Primitive, 0)
SEQUENCE = asn1.Tag(asn1.Numbers.Sequence, asn1.Types.Constructed, asn1.Classes.Universal)
PROPERTIES = asn1.Tag(0, asn1.Types.Constructed, asn1.Classes.Context)

class _IM4PDecoder(asn1.Decoder):
    """Known IM4P fields use canonical DER, not arbitrary BER forms."""

    def _read_tag(self):
        tag = self._read_byte()
        if tag & 0x1f == 0x1f:
            raise asn1.Error("Unexpected high-tag form in IM4P")
        return asn1.Tag(tag & 0x1f, tag & 0x20, tag & 0xc0)

    def _read_length(self):
        length = self._read_byte()
        if length < 0x80:
            return length
        count = length & 0x7f
        if not 1 <= count <= 4:
            raise asn1.Error("Invalid IM4P length")
        data = self._read_bytes(count)
        length = int.from_bytes(data, "big")
        if not data[0] or length < 0x80:
            raise asn1.Error("Noncanonical IM4P length")
        return length


def enter_sequence(decoder, what):
    tag = decoder.peek()
    if tag != SEQUENCE:
        raise IM4PError(f"IM4P {what} is not a sequence")
    decoder.enter()

def read_field(decoder, expected, what):
    if decoder.peek() is None:
        raise IM4PError(f"IM4P {what} is missing")
    tag, value = decoder.read()
    if tag != expected:
        raise IM4PError(f"IM4P {what} has the wrong type")
    return value

def decode_header(decoder):
    enter_sequence(decoder, "container")

    if read_field(decoder, IA5STRING, "magic") != "IM4P":
        raise IM4PError("IM4P magic not found")

    name = read_field(decoder, IA5STRING, "type")
    unk = read_field(decoder, IA5STRING, "description")
    data = read_field(decoder, OCTETSTRING, "payload")

    return name, data

def img4p_extract(data):
    try:
        decoder = _IM4PDecoder()
        decoder.start(data)
        name, cdata = decode_header(decoder)

        # Match FirmwareImage.decode: optional compression metadata, then
        # optional [0] payload properties. The properties are opaque here, but
        # their enclosing DER length must fit and no further fields may follow.
        raw_size = None
        tag = decoder.peek()
        if tag == SEQUENCE:
            enter_sequence(decoder, "compression info")
            if read_field(decoder, INTEGER, "compression type") != 1:
                raise IM4PError("IM4P compression type is not LZFSE")
            raw_size = read_field(decoder, INTEGER, "uncompressed size")
            check_raw_size(raw_size)
            if decoder.peek() is not None:
                raise IM4PError("IM4P compression info has extra fields")
            decoder.leave()

        if decoder.peek() == PROPERTIES:
            decoder.read()
        if decoder.peek() is not None:
            raise IM4PError("IM4P has unexpected trailing fields")
        decoder.leave()
        if decoder.peek() is not None:
            raise IM4PError("IM4P has bytes outside its container")
    except asn1.Error as e:
        raise IM4PError(f"IM4P is not valid DER: {e}") from e

    return name, cdata if raw_size is None else decode_lzfse(cdata, raw_size)

if __name__ == "__main__":
    import sys

    data = open(sys.argv[1], "rb").read()
    name, raw = img4p_extract(data)
    with open(sys.argv[2], "wb") as fd:
        fd.write(raw)
