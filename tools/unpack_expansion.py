#!/usr/bin/env python3
"""Unpack the "Undiscovered Worlds" expansion installer for Populous: The Beginning.

    tools/unpack_expansion.py <installer.exe> <outdir>

The installer is a Win32 self-extracting archive.  It is NEVER executed: this is
a pure-Python (stdlib only) re-implementation of its container walk and its
decompressor, derived by disassembling the PE stub statically on macOS.

Nothing here is wired into the game.  The output is reference data for comparing
decodes against, in the same spirit as `--gfx preset=faithful`.


THE STUB
--------
PE32, MSVC 6, linked 2002-05-13, 4 sections, image ends at 0x16000.  It has no
version resource and no vendor string; the only self-identification is the
window classes "InstItClass" / "UninstItClass", which match no installer product
we could find.  Everything from the end of the last section to EOF is an
overlay, and the overlay is the archive.

The overlay offset is NOT a constant in the code.  The builder patches it into
.data at VA 0x412036, behind the 6-byte marker "ww\\x67\\x54\\x29\\x48"; the stub
reads its own first 0x16000 bytes and then starts walking from wherever the file
pointer landed.  We recompute it from the section table instead, which gives the
same 0x16000 and works on any build.


CONTAINER  (confidence: HIGH -- the walk closes on EOF with zero slack)
----------------------------------------------------------------------
The overlay is a chain of tagged chunks.  Each chunk is an 8-byte header
followed by its body, and the next chunk begins immediately after that body:

    u16 tag         0x1234..0x1242, or 0x7f7f to terminate
    u16 flags       bit 0 = body is compressed
    u32 length      bytes of body following the header

A compressed body is `u32 uncompressed_size` followed by the bit stream, so the
stream itself is `length - 4` bytes.  An uncompressed body is `length` raw bytes.

Tag 0x7f7f terminates the chunk list and introduces the file heap: its body
begins with `u32 heap_size`, and the heap starts immediately after that u32 and
runs to EOF.  For this file the heap base is 0x23e21 and heap_size is 5,214,737,
which lands exactly on the 5,361,714-byte file size.

Chunks present in this installer (tag: compressed -> uncompressed):

    0x1234  global flags, stored raw, 4 bytes = 0x00000011
    0x1235  splash bitmap                7695  ->  36918   (BMP, 128x280 8bpp)
    0x1236  banner bitmap              11979  ->  84382   (BMP, 310x267 8bpp)
    0x1237  product title string           59  ->     52
    0x1239  dialog templates             831  ->   2508
    0x123a  THE FILE TABLE             12756  ->  44999
    0x123c  serial strings                26  ->     22
    0x123d  install options blob          43  ->     68
    0x123e  localized UI text           1475  ->   3897
    0x123f  the uninstaller PE, verbatim 21905 ->  57344

Tag dispatch in the stub is a 15-entry jump table at VA 0x4075e0 indexed by
(tag - 0x1234); 0x7f7f is special-cased ahead of it at VA 0x4072da.


FILE TABLE  (chunk 0x123a; confidence: HIGH -- walks the block exactly)
----------------------------------------------------------------------
    u32 count                       526 for this file
    then `count` variable-length records:

    +0x00  u16  record length, INCLUDING these 2 bytes  (stepped at VA 0x4027a9)
    +0x02  u16  runtime scratch; always 0 on disk
    +0x06  u32  heap offset, relative to the heap base
    +0x0a  u32  compressed size
    +0x0e  u32  uncompressed size
    +0x12  u32  checksum XOR key   (0 means "no checksum stored")
    +0x16  u8   flags -- selects the size of the variable part, see below
    +0x17  u8   destination-root selector
    +0x1a  u8   action kind
    +0x1e  u16  disk index (multi-volume; always 0 here)

The string area is at a FLAGS-DEPENDENT offset -- this is the single easiest
thing in the format to get wrong:

    name_area = 0x24 + (0x14 if flags & 6 else 0) + (0x18 if flags & 8 else 0)

The 0x18 is three FILETIMEs (create/access/write, fed to SetFileTime).  The
first NUL-terminated string at `name_area` is the destination path, using
backslashes; further strings (directory, program group, shortcut) may follow.

Only flags 1 and 8 occur here.  Getting this wrong costs exactly one filename:
record 0 is the generated uninstaller, and it is the only record with flags=1
(no timestamps), so a decoder that hardcodes +0x3c reads garbage for it.

Heap offsets are strictly sequential with no gaps, and the last record's
offset+compressed_size equals heap_size exactly.


COMPRESSION  (confidence: HIGH -- 525/526 checksums agree on one key)
---------------------------------------------------------------------
Info-ZIP inflate (the classic zlib-1.0-era huft_build/inflate_codes engine,
compiled into the stub at VA 0x408c99 / 0x40909b) with exactly THREE deliberate
deviations from RFC 1951.  Everything else -- LSB-first bit packing, canonical
Huffman, the length/distance base and extra-bit tables, the 32 KiB window, the
16/17/18 repeat codes, HLIT+257 / HDIST+1 / HCLEN+4, and the fixed-block code
lengths (144x8, 112x9, 24x7, 8x8 and 30x5) -- is bit-for-bit standard.

  1. BLOCK HEADER IS FOUR BITS, not three.        (VA 0x409b7a)
        bits 0..2 = block type, bit 3 = BFINAL
        type 5 = fixed Huffman, 6 = dynamic, 7 = stored; anything else is an
        error.  RFC 1951 is 1 bit BFINAL then 2 bits BTYPE.
     This alone is why every stock zlib/raw-deflate probe fails on the very
     first block header, at every offset and every bit alignment.

  2. THE CODE-LENGTH-CODE ORDER IS DIFFERENT.      (VA 0x409ab1)
        18,17,16,0,1,2,3,...,15
     RFC 1951 uses 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15.

  3. STORED BLOCKS HAVE NO NLEN.                   (VA 0x409932)
     Byte-align, read a 16-bit LEN, copy LEN bytes.  There is no complement
     word and none is consumed.

Deviations 1 and 3 are visible in the clear in chunk 0x1237, whose entire
compressed body is `0f 34 00` followed by 52 bytes of readable ASCII: four
header bits (type 7, final 1) + four pad bits + LEN=0x34 + the literal bytes.


INTEGRITY CHECK  (confidence: HIGH)
-----------------------------------
Not CRC-32 -- the stub contains no CRC table at all.  It is a rotate-left-1
then add accumulator over little-endian u32s with a byte-wise tail (VA
0x402502), seeded 0.  The value stored at record +0x12 is that checksum XORed
with a per-installer salt.

The salt starts life as a checksum over the stub's own .text between the
markers "wwINSS" (0x1245) and "wwINSE" (0x78ed) -- a tamper check -- and is then
folded again with a string from the install script, so it cannot be recomputed
without emulating the script interpreter.  We therefore RECOVER it instead: the
salt is the XOR delta that every record agrees on.  That is a stronger check
than hardcoding a constant, because a mis-decoded member cannot accidentally
agree with the other 524.  For this installer the salt is 0x4251A3F5.

ENCRYPTION: none.  The stub has a rolling XOR cipher at VA 0x4017a4, but the
caller at 0x4032fc skips it unless a password is configured (key length at
0x414b60), and this installer configures none.


DEAD ENDS -- see docs/formats/expansion-sfx.md before retrying any of these.
"""

import os
import struct
import sys

MASK32 = 0xFFFFFFFF

# --- RFC 1951 tables, used unchanged -----------------------------------------
LBASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51,
         59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
LEXT = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4,
        5, 5, 5, 5, 0]
DBASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385,
         513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
DEXT = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10,
        10, 11, 11, 12, 12, 13, 13]

# --- deviation 2: the code-length-code permutation ---------------------------
BORDER = [18, 17, 16] + list(range(16))

FIXED_LIT = [8] * 144 + [9] * 112 + [7] * 24 + [8] * 8
FIXED_DIST = [5] * 30

HEAP_TAG = 0x7F7F
TABLE_TAG = 0x123A


class Bits:
    """LSB-first bit reader over a bytes object."""

    __slots__ = ('d', 'p', 'b', 'n')

    def __init__(self, data, pos=0):
        self.d = data
        self.p = pos
        self.b = 0
        self.n = 0

    def get(self, k):
        b, n = self.b, self.n
        while n < k:
            b |= self.d[self.p] << n
            self.p += 1
            n += 8
        self.b = b >> k
        self.n = n - k
        return b & ((1 << k) - 1)

    def align(self):
        """Discard bits up to the next byte boundary."""
        drop = self.n & 7
        self.b >>= drop
        self.n -= drop

    def end(self):
        """Offset one past the last byte actually consumed."""
        return self.p - self.n // 8


def build(lengths):
    """Canonical Huffman code assignment -> ({(nbits, code): symbol}, maxbits)."""
    maxlen = max(lengths) if lengths else 0
    if maxlen == 0:
        return {}, 0
    count = [0] * (maxlen + 1)
    for L in lengths:
        if L:
            count[L] += 1
    code = 0
    nextcode = [0] * (maxlen + 2)
    for bits in range(1, maxlen + 1):
        code = (code + count[bits - 1]) << 1
        nextcode[bits] = code
    table = {}
    for sym, L in enumerate(lengths):
        if L:
            table[(L, nextcode[L])] = sym
            nextcode[L] += 1
    return table, maxlen


def decode_sym(bs, table, maxlen):
    """Read one Huffman symbol.  Codes are consumed MSB-of-code first."""
    code = 0
    for L in range(1, maxlen + 1):
        code = (code << 1) | bs.get(1)
        sym = table.get((L, code))
        if sym is not None:
            return sym
    raise ValueError('bad Huffman code')


def inflate(data, pos=0, expected=None):
    """The stub's modified inflate.  Returns (bytes, offset one past the stream)."""
    bs = Bits(data, pos)
    out = bytearray()
    while True:
        header = bs.get(4)                       # deviation 1
        btype, final = header & 7, (header >> 3) & 1

        if btype == 7:                           # stored -- deviation 3
            bs.align()
            n = bs.get(16)
            for _ in range(n):
                out.append(bs.get(8))

        elif btype in (5, 6):
            if btype == 5:
                lit, dist = FIXED_LIT, FIXED_DIST
            else:
                hlit = bs.get(5) + 257
                hdist = bs.get(5) + 1
                hclen = bs.get(4) + 4
                if hlit > 286 or hdist > 30:
                    raise ValueError('bad dynamic header')
                cl = [0] * 19
                for i in range(hclen):
                    cl[BORDER[i]] = bs.get(3)    # deviation 2
                ctab, cmax = build(cl)
                lens = []
                total = hlit + hdist
                while len(lens) < total:
                    s = decode_sym(bs, ctab, cmax)
                    if s < 16:
                        lens.append(s)
                    elif s == 16:
                        if not lens:
                            raise ValueError('repeat with no previous length')
                        lens += [lens[-1]] * (bs.get(2) + 3)
                    elif s == 17:
                        lens += [0] * (bs.get(3) + 3)
                    else:
                        lens += [0] * (bs.get(7) + 11)
                if len(lens) > total:
                    raise ValueError('code length overrun')
                lit, dist = lens[:hlit], lens[hlit:total]

            ltab, lmax = build(lit)
            dtab, dmax = build(dist)
            while True:
                s = decode_sym(bs, ltab, lmax)
                if s < 256:
                    out.append(s)
                elif s == 256:
                    break
                else:
                    i = s - 257
                    length = LBASE[i] + bs.get(LEXT[i])
                    di = decode_sym(bs, dtab, dmax)
                    d = DBASE[di] + bs.get(DEXT[di])
                    if d > len(out):
                        raise ValueError('distance too far back')
                    start = len(out) - d
                    for k in range(length):
                        out.append(out[start + k])
        else:
            raise ValueError('bad block type %d' % btype)

        if final:
            break
    if expected is not None and len(out) != expected:
        raise ValueError('size mismatch: got %d, declared %d' % (len(out), expected))
    return bytes(out), bs.end()


def checksum(buf):
    """The stub's integrity accumulator (VA 0x402502): rotate left 1, then add."""
    a = 0
    n = len(buf) // 4
    for v in struct.unpack_from('<%dI' % n, buf, 0) if n else ():
        a = ((((a << 1) | (a >> 31)) & MASK32) + v) & MASK32
    for k in range(n * 4, len(buf)):
        a = ((((a << 1) | (a >> 31)) & MASK32) + buf[k]) & MASK32
    return a


def overlay_offset(data):
    """End of the last PE section == start of the archive overlay."""
    if data[:2] != b'MZ':
        raise ValueError('not a PE file')
    e_lfanew = struct.unpack_from('<I', data, 0x3C)[0]
    if data[e_lfanew:e_lfanew + 4] != b'PE\0\0':
        raise ValueError('no PE header')
    nsec = struct.unpack_from('<H', data, e_lfanew + 6)[0]
    optsz = struct.unpack_from('<H', data, e_lfanew + 20)[0]
    sect = e_lfanew + 24 + optsz
    end = 0
    for i in range(nsec):
        raw_size, raw_ptr = struct.unpack_from('<II', data, sect + i * 40 + 16)
        end = max(end, raw_ptr + raw_size)
    return end


def read_chunks(data, start):
    """Walk the tagged-chunk list.  Yields (tag, body_bytes); stops after 0x7f7f."""
    off = start
    while off + 8 <= len(data):
        tag, flags, length = struct.unpack_from('<HHI', data, off)
        body = off + 8
        if tag == HEAP_TAG:
            yield tag, data[body:body + 4]
            return
        if flags & 1:
            usize = struct.unpack_from('<I', data, body)[0]
            blob, _ = inflate(data, body + 4, expected=usize)
        else:
            blob = data[body:body + length]
        yield tag, blob
        off = body + length
    raise ValueError('chunk list ran off the end without a 0x7f7f terminator')


def parse_table(table):
    """Walk the 0x123a file table.  Yields dicts, one per archived member."""
    count = struct.unpack_from('<I', table, 0)[0]
    off = 4
    for _ in range(count):
        size = struct.unpack_from('<H', table, off)[0]
        if size < 0x24 or off + size > len(table):
            raise ValueError('bad record size %d at %d' % (size, off))
        rec = table[off:off + size]
        heap_off, csize, usize, stored = struct.unpack_from('<IIII', rec, 6)
        flags = rec[0x16]
        # The string area moves depending on the optional fixed blocks.
        name_at = 0x24 + (0x14 if flags & 6 else 0) + (0x18 if flags & 8 else 0)
        end = rec.index(b'\0', name_at)
        yield {
            'name': rec[name_at:end].decode('latin-1'),
            'heap_off': heap_off,
            'csize': csize,
            'usize': usize,
            'stored': stored,
            'flags': flags,
        }
        off += size
    if off != len(table):
        raise ValueError('file table did not close: %d of %d' % (off, len(table)))


def safe_path(outdir, name):
    """Map an archive path into outdir, refusing traversal and absolute paths."""
    parts = [p for p in name.replace('\\', '/').split('/') if p not in ('', '.')]
    if not parts or any(p == '..' for p in parts) or ':' in parts[0]:
        raise ValueError('unsafe archive path %r' % name)
    return os.path.join(outdir, *parts)


def unpack(exe_path, outdir):
    data = open(exe_path, 'rb').read()
    base = overlay_offset(data)

    chunks = {}
    heap_size = None
    for tag, blob in read_chunks(data, base):
        if tag == HEAP_TAG:
            heap_size = struct.unpack_from('<I', blob, 0)[0]
        else:
            chunks[tag] = blob

    heap_base = len(data) - heap_size
    if heap_base + heap_size != len(data):
        raise ValueError('heap does not end at EOF')
    if TABLE_TAG not in chunks:
        raise ValueError('no file table (chunk 0x123a) in this installer')

    records = list(parse_table(chunks[TABLE_TAG]))

    # Pass 1: decompress everything and recover the checksum salt.
    blobs = []
    deltas = {}
    for r in records:
        start = heap_base + r['heap_off']
        blob, _ = inflate(data, start, expected=r['usize'])
        blobs.append(blob)
        if r['stored']:
            deltas[checksum(blob) ^ r['stored']] = deltas.get(
                checksum(blob) ^ r['stored'], 0) + 1

    if not deltas:
        raise ValueError('no checksums stored; cannot verify')
    salt, agree = max(deltas.items(), key=lambda kv: kv[1])
    signed = sum(1 for r in records if r['stored'])
    print('checksum salt 0x%08X, agreed by %d of %d signed records'
          % (salt, agree, signed))
    if agree != signed:
        raise ValueError('checksums disagree -- decode is wrong for %d records'
                         % (signed - agree))

    # Pass 2: write.  Two records can share a destination name -- here the
    # uninstaller appears twice, once as the PE itself and once as the tagged
    # chunk stream the installer appends to it as its own overlay (the same
    # container format, nested).  Never let the second silently clobber the
    # first; give it a suffix and say so.
    written = 0
    used = {}
    for r, blob in zip(records, blobs):
        path = safe_path(outdir, r['name'])
        n = used.get(path, 0)
        used[path] = n + 1
        if n:
            print('name collision: %s occurs %d times; writing part %d as .dup%d'
                  % (r['name'], n + 1, n + 1, n))
            path += '.dup%d' % n
        os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
        with open(path, 'wb') as fh:
            fh.write(blob)
        written += 1

    total = sum(len(b) for b in blobs)
    print('%d members -> %d files, %d bytes, in %s'
          % (len(records), written, total, outdir))
    return records, blobs


def main(argv):
    if len(argv) != 3:
        sys.stderr.write('usage: %s <installer.exe> <outdir>\n' % argv[0])
        return 2
    unpack(argv[1], argv[2])
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
