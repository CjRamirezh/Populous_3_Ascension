#!/usr/bin/env python3
"""Tests for tools/unpack_expansion.py (CLAUDE.md rule 6: test every binary parser).

    tools/test_unpack_expansion.py

Runs with no arguments and needs NO external data: the codec vectors below are
real streams lifted out of the installer and embedded here, so the test works on
a clean checkout where oldgamefiles/ is absent (it is gitignored).

If the installer IS present the end-to-end checks run too, otherwise they skip.

The negative controls matter as much as the positive ones. Each of the three
deviations from RFC 1951 is checked to be load-bearing: undo it and the vector
must FAIL to decode. Without that, "it decodes" is not evidence the deviation is
real -- a decoder can be accidentally right about a rule it never exercises.
"""

import base64
import hashlib
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unpack_expansion as U

HERE = os.path.dirname(os.path.abspath(__file__))
INSTALLER = os.path.join(HERE, '..', 'oldgamefiles', 'undiscovered_worlds_v1.1.exe')

# Real streams from the installer, one per block type, with the sha256 of the
# bytes they must produce. 'stored' is chunk 0x1237, 'fixed' 0x123d,
# 'fixed2' 0x123c, 'dynamic' 0x1239.
VECTORS = {
    'stored': (
        'DzQAUG9wdWxvdXM6IFRoZSBCZWdpbm5pbmcgLSBVbmRpc2NvdmVyZWQgV29ybGRzIFBhdGNoAA==',
        '0210eb57a8cd0405cf4cf7c777fd2e4e87901fd1f98b4a8b15c93faff9da2e5c', 52),
    'fixed': (
        'zcDAwPD//3+GpyACCexhgtDMTIxMvonF+XkMpQWpRQyJJakMGAAA',
        '94eec113404566ef16540bc44c8de5c20640e7546384b6bbe3feec88879e6430', 68),
    'fixed2': (
        '7eVsaAAERiZGDIYGTgYeBhYm5pYMAA==',
        '37e662391e234edc421f2429968ca52a2399f477cbe47a7c72e6640d2b6bfe1e', 22),
    'dynamic': (
        'nmueHe6Wk77pzNBWEQgxEY2ERkN1QRCNiYYNaKuyQGlAN6ysUl8hUsH4WpgWovGRuHCHK9kYQ8SN'
        'BqOJhJ3+AerGjRuT+n4GX9H6zZ17O7ftQFA3TjPNzPzuOfe8bxOAGd6PDCBqAn28my1gmvcFGzgR'
        'BAIhoC4MtAMJLkUF2rAUEeMJ3CuEDqTQj2N85vIO55sNC7twA5/MfH5YrgsKFQ6bRK0RwGeNGTCE'
        '7luYwjpU8T2fz0BdLnsuWcCHZSV7Z3pM2ZKkLZO05W1hv2k8lJ44V73xuODJdvQgwjuJwxgSTykM'
        '4iD2FWn8v71rt9w8LRBvDpufd1kEhJzJXN5khl9qHnjsvGCvfFmXYC80limwMFktckUsK9lyXKZ3'
        'r8myJZ6PktWRvRGeN4ufeym9zThEz75pehUbJFtJ9tWHmWgVct995VqF3I+yiBqop396RL3Kj4fG'
        'Em7+bYzjqvA0WyRdQbnZpIOytyyumsAG7NWqYFjaFcRiLKNUzie+q8jOkr3X2EJZkYuwAldQiQ8+'
        'clVooU0hfPTJp4UYc7ZHy6fyxJojDp50taiGnK/mNWWV4rGuWavPwkhJ9Xmx/VeL1s5h0f4yi1R9'
        'rsYO7lOFGa0zTcksZm6CXfhFY57OSyWecCZl3IxU41n+AS76eALZMTZzeo8ZTcHrmJ4aVX8N7O1O'
        'JK18fkQxU7FBsjiOkJ0pzCYz4VZEA8uldDYp1iKYPptUBdn09w67u7i6huWcHMVdsnarvPJsHKAt'
        'YcR0ZmWFXCVj08v/jFXkn2RTZHHs1vxj50pmG73UuUno7ORkG8JRzrmtfOpntJyZN8BpF0EUO3ES'
        'aX5rlRpiUPqrDUd/WosR4yDYKdwXcaiynDhEZWbSMuvumtN4io3Meo1c0801SfRxzy5O3X7uqmfb'
        'FG+NxrZ5zmh1krTxPEjMcpLcJis/SdQMCWKJEdF6QHVQ6A9PC6WxgjuNo6aoq8KFfDTiGmPxU+uA'
        'sDy3KrFesF++LCZY3pd1CwbLjyUFM3xZWrCAVR4Vm305zlz5Tbq/i0oQ56gxUjRP4hiTrAnXaZRp'
        '6eedlx9HLucza7ZwBjQVzsIoNnPfARynFSmx8jc=',
        '8d745e7001323a93644438ebc8c1452464eb955973723e8bb951b16186799900', 2508),
}

RFC1951_BORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

_fails = []
_ran = [0]


def check(cond, what):
    _ran[0] += 1
    if not cond:
        _fails.append(what)
        print('  FAIL %s' % what)


def vec(name):
    b64, digest, size = VECTORS[name]
    return base64.b64decode(b64), digest, size


# --- 1. the codec reproduces every block type -------------------------------
def test_vectors():
    for name in sorted(VECTORS):
        data, digest, size = vec(name)
        out, end = U.inflate(data, 0, expected=size)
        check(hashlib.sha256(out).hexdigest() == digest, '%s: sha256' % name)
        check(len(out) == size, '%s: length %d != %d' % (name, len(out), size))
        check(end == len(data), '%s: consumed %d of %d' % (name, end, len(data)))
    # the stored vector is readable ASCII, so assert it literally
    out, _ = U.inflate(vec('stored')[0])
    check(out == b'Populous: The Beginning - Undiscovered Worlds Patch\0',
          'stored: exact bytes')


# --- 2. each deviation from RFC 1951 is load-bearing ------------------------
def test_deviation_1_block_header():
    """4-bit header (3 type + BFINAL). With RFC's 1+2 every vector must break.

    The real streams encode type 5/6/7 in a 4-bit field, so a reader using
    RFC 1951's 1-bit BFINAL + 2-bit BTYPE cannot both pick the right block type
    and stay in bit phase.
    """
    broke = 0
    for name in sorted(VECTORS):
        data, digest, size = vec(name)
        try:
            out = _inflate_with(data, header='rfc')
            if hashlib.sha256(out).hexdigest() != digest:
                broke += 1
        except Exception:
            broke += 1
    check(broke == len(VECTORS),
          'deviation 1 load-bearing: RFC header decoded %d/%d anyway'
          % (len(VECTORS) - broke, len(VECTORS)))


def test_deviation_2_clen_order():
    """The 18,17,16,0.. permutation. RFC's order must break the dynamic vector."""
    data, digest, size = vec('dynamic')
    saved = U.BORDER[:]
    try:
        U.BORDER[:] = RFC1951_BORDER
        try:
            out, _ = U.inflate(data, 0)
            ok = hashlib.sha256(out).hexdigest() == digest
        except Exception:
            ok = False
    finally:
        U.BORDER[:] = saved
    check(not ok, 'deviation 2 load-bearing: RFC clen order still decoded')
    # and confirm the real order is restored and still works
    out, _ = U.inflate(data, 0, expected=size)
    check(hashlib.sha256(out).hexdigest() == digest, 'clen order restored')


def test_deviation_3_stored_nlen():
    """Stored blocks carry LEN and no NLEN complement."""
    data, _, size = vec('stored')
    # 0f 34 00 == type 7, final, pad, LEN=0x34=52, then 52 literal bytes.
    check(data[0] == 0x0F, 'stored header byte is 0x0f')
    check(struct.unpack_from('<H', data, 1)[0] == size,
          'stored LEN field == output size')
    check(len(data) == 3 + size, 'stored stream is 3 + LEN bytes (no NLEN)')
    # If an NLEN were present the payload would start 2 bytes later and the
    # text would not be at offset 3.
    check(data[3:3 + 8] == b'Populous', 'stored payload starts at offset 3')


def _inflate_with(data, header='uw'):
    """Re-run inflate with an RFC-style 1+2 bit block header, for the control."""
    bs = U.Bits(data, 0)
    out = bytearray()
    guard = 0
    while True:
        guard += 1
        if guard > 64:
            raise ValueError('too many blocks')
        if header == 'rfc':
            final = bs.get(1)
            btype = bs.get(2)
            btype = {0: 7, 1: 5, 2: 6}.get(btype, -1)
        else:
            h = bs.get(4)
            btype, final = h & 7, (h >> 3) & 1
        if btype == 7:
            bs.align()
            n = bs.get(16)
            for _ in range(n):
                out.append(bs.get(8))
        elif btype in (5, 6):
            if btype == 5:
                lit, dist = U.FIXED_LIT, U.FIXED_DIST
            else:
                hlit = bs.get(5) + 257
                hdist = bs.get(5) + 1
                hclen = bs.get(4) + 4
                if hlit > 286 or hdist > 30:
                    raise ValueError('bad dynamic header')
                cl = [0] * 19
                for i in range(hclen):
                    cl[U.BORDER[i]] = bs.get(3)
                ctab, cmax = U.build(cl)
                lens, total = [], hlit + hdist
                while len(lens) < total:
                    s = U.decode_sym(bs, ctab, cmax)
                    if s < 16:
                        lens.append(s)
                    elif s == 16:
                        if not lens:
                            raise ValueError('bad repeat')
                        lens += [lens[-1]] * (bs.get(2) + 3)
                    elif s == 17:
                        lens += [0] * (bs.get(3) + 3)
                    else:
                        lens += [0] * (bs.get(7) + 11)
                if len(lens) > total:
                    raise ValueError('overrun')
                lit, dist = lens[:hlit], lens[hlit:total]
            ltab, lmax = U.build(lit)
            dtab, dmax = U.build(dist)
            while True:
                s = U.decode_sym(bs, ltab, lmax)
                if s < 256:
                    out.append(s)
                elif s == 256:
                    break
                else:
                    i = s - 257
                    ln = U.LBASE[i] + bs.get(U.LEXT[i])
                    di = U.decode_sym(bs, dtab, dmax)
                    d = U.DBASE[di] + bs.get(U.DEXT[di])
                    if d > len(out):
                        raise ValueError('distance too far')
                    st = len(out) - d
                    for k in range(ln):
                        out.append(out[st + k])
        else:
            raise ValueError('bad type')
        if final:
            return bytes(out)


def test_not_stock_deflate():
    """Stock zlib must fail on every vector -- this is not plain deflate."""
    for name in sorted(VECTORS):
        data, digest, _ = vec(name)
        ok = False
        for wbits in (-15, -14, -13, -12, -11, -10, -9, -8, 15, 47):
            try:
                out = zlib.decompress(data, wbits)
                if hashlib.sha256(out).hexdigest() == digest:
                    ok = True
            except Exception:
                pass
        check(not ok, '%s: stock zlib decoded it (should not)' % name)


# --- 3. the checksum --------------------------------------------------------
def test_checksum():
    out, _ = U.inflate(vec('stored')[0])
    check(U.checksum(out) == 0x611CDF5B, 'checksum of the title string')
    check(U.checksum(b'') == 0, 'checksum of empty input')
    # tail path: length not a multiple of 4
    check(U.checksum(b'\x01') == 1, 'checksum single byte')
    check(U.checksum(b'\x01\x00\x00\x00\x02') == 4, 'checksum with byte tail')


# --- 4. container + file table, on a synthetic archive ----------------------
def stored_stream(payload):
    """Encode payload as one final stored block, per deviation 1 + 3."""
    return b'\x0f' + struct.pack('<H', len(payload)) + payload


def make_archive(members, salt=0x4251A3F5):
    """Build a minimal installer image: fake PE header + chunks + heap."""
    # --- heap
    heap = b''
    recs = []
    for name, payload in members:
        stream = stored_stream(payload)
        recs.append((name, len(heap), len(stream), len(payload),
                     U.checksum(payload) ^ salt))
        heap += stream
    # --- file table
    table = struct.pack('<I', len(recs))
    for name, off, csize, usize, ck in recs:
        # `body` is everything from +0x02 on; the u16 size at +0x00 is prepended.
        body = struct.pack('<HH', 0, 0)                       # +0x02, +0x04
        body += struct.pack('<IIII', off, csize, usize, ck)   # +0x06..+0x15
        body += bytes([8]) + bytes(0x24 - 0x17)               # +0x16 flags=8, pad
        body += bytes(0x18)                                   # three FILETIMEs
        body += name.encode('latin-1') + b'\0'
        table += struct.pack('<H', 2 + len(body)) + body

    def chunk(tag, body, compressed=True):
        if compressed:
            payload = struct.pack('<I', len(body)) + stored_stream(body)
        else:
            payload = body
        return struct.pack('<HHI', tag, 1 if compressed else 0, len(payload)) + payload

    overlay = chunk(0x1234, struct.pack('<I', 0x11), compressed=False)
    overlay += chunk(0x123A, table)
    overlay += struct.pack('<HHI', 0x7F7F, 0, len(heap) + 4)
    overlay += struct.pack('<I', len(heap)) + heap

    # --- a minimal but real PE header so overlay_offset() finds the overlay
    stub = bytearray(0x200)
    stub[0:2] = b'MZ'
    e = 0x80
    struct.pack_into('<I', stub, 0x3C, e)
    stub[e:e + 4] = b'PE\0\0'
    struct.pack_into('<H', stub, e + 6, 1)      # 1 section
    struct.pack_into('<H', stub, e + 20, 0xE0)  # optional header size
    sect = e + 24 + 0xE0
    struct.pack_into('<II', stub, sect + 16, 0x100, 0x100)  # rawsize, rawptr
    return bytes(stub) + overlay


def test_container_roundtrip():
    members = [
        ('levels\\levl9001.dat', bytes(range(256)) * 8),
        ('data\\fenew\\thing.bin', b'hello world' * 3),
        ('top.txt', b''),
    ]
    img = make_archive(members)
    check(U.overlay_offset(img) == 0x200, 'overlay offset from section table')

    chunks = {}
    heap_size = None
    for tag, blob in U.read_chunks(img, U.overlay_offset(img)):
        if tag == U.HEAP_TAG:
            heap_size = struct.unpack_from('<I', blob, 0)[0]
        else:
            chunks[tag] = blob
    check(heap_size is not None, 'heap terminator found')
    # the heap must be the archive's tail: base+size lands exactly on EOF, and
    # the first member stream must start there (not one byte either side).
    base = len(img) - heap_size
    check(img[base] == 0x0F, 'heap base lands on the first stored block header')
    check(chunks[0x1234] == struct.pack('<I', 0x11), 'raw chunk passes through')
    check(U.TABLE_TAG in chunks, "file table chunk present")

    recs = list(U.parse_table(chunks[U.TABLE_TAG]))
    check(len(recs) == len(members), 'record count %d' % len(recs))
    for r, (name, payload) in zip(recs, members):
        check(r['name'] == name, 'name %r' % r['name'])
        out, _ = U.inflate(img, base + r['heap_off'], expected=r['usize'])
        check(out == payload, 'payload of %s' % name)
        check(U.checksum(out) ^ r['stored'] == 0x4251A3F5, 'salt of %s' % name)


def test_table_rejects_garbage():
    bad = struct.pack('<I', 1) + struct.pack('<H', 3) + b'\0'
    try:
        list(U.parse_table(bad))
        ok = False
    except ValueError:
        ok = True
    check(ok, 'parse_table rejects an undersized record')


def test_name_offset_depends_on_flags():
    """The flags-dependent string area is the easiest field to get wrong."""
    for flags, expect in ((1, 0x24), (8, 0x24 + 0x18),
                          (2, 0x24 + 0x14), (0xE, 0x24 + 0x14 + 0x18)):
        got = 0x24 + (0x14 if flags & 6 else 0) + (0x18 if flags & 8 else 0)
        check(got == expect, 'name offset for flags=%d' % flags)

    # a flags=1 record must be read at +0x24, not the +0x3c that flags=8 uses
    body = struct.pack('<HH', 0, 0)                  # +0x02, +0x04
    body += struct.pack('<IIII', 0, 1, 1, 0)         # +0x06..+0x15
    body += bytes([1]) + bytes(0x24 - 0x17)          # +0x16 flags=1, pad to +0x24
    body += b'Remove.exe\0'
    table = struct.pack('<I', 1) + struct.pack('<H', 2 + len(body)) + body
    got = list(U.parse_table(table))[0]
    check(got['name'] == 'Remove.exe', 'flags=1 name read at +0x24, got %r'
          % got['name'])


# --- 5. path safety ---------------------------------------------------------
def test_safe_path():
    check(U.safe_path('/out', 'a\\b.dat') == os.path.join('/out', 'a', 'b.dat'),
          'backslash path maps into outdir')
    for bad in ('..\\evil.dat', 'a\\..\\..\\evil', 'C:\\windows\\x', '', '\\'):
        try:
            U.safe_path('/out', bad)
            ok = False
        except ValueError:
            ok = True
        check(ok, 'rejects unsafe path %r' % bad)


# --- 6. end-to-end, only if the installer is on this machine ----------------
def test_real_installer():
    path = os.path.normpath(INSTALLER)
    if not os.path.exists(path):
        print('  skip: %s not present' % path)
        return
    data = open(path, 'rb').read()
    base = U.overlay_offset(data)
    check(base == 0x16000, 'overlay at 0x16000, got 0x%x' % base)
    chunks = {}
    heap_size = None
    for tag, blob in U.read_chunks(data, base):
        if tag == U.HEAP_TAG:
            heap_size = struct.unpack_from('<I', blob, 0)[0]
        else:
            chunks[tag] = blob
    check(heap_size == 5214737, 'heap size %s' % heap_size)
    check(len(data) - heap_size == 0x23e21, 'heap base 0x23e21')
    check(chunks[0x1237] == b'Populous: The Beginning - Undiscovered Worlds Patch\0',
          'product title chunk')

    recs = list(U.parse_table(chunks[U.TABLE_TAG]))
    check(len(recs) == 526, 'record count 526, got %d' % len(recs))
    # heap offsets strictly sequential, closing exactly on heap_size
    pos = 0
    seq = True
    for r in recs:
        if r['heap_off'] != pos:
            seq = False
        pos += r['csize']
    check(seq, 'heap offsets strictly sequential')
    check(pos == heap_size, 'offsets close on heap_size (%d vs %d)' % (pos, heap_size))
    # record 0 is the flags=1 uninstaller -- the one a hardcoded +0x3c breaks
    check(recs[0]['flags'] == 1, 'record 0 has flags=1')
    check(recs[0]['name'] == 'Remove Undiscovered Worlds.exe',
          'record 0 name %r' % recs[0]['name'])
    # spot-check three members end to end, including a level file
    names = {r['name'].lower(): r for r in recs}
    lvl = names.get('levluw\\levl2057.dat')
    check(lvl is not None and lvl['usize'] == 192137, 'levl2057.dat is 192137 bytes')
    if lvl:
        blob, _ = U.inflate(data, len(data) - heap_size + lvl['heap_off'],
                            expected=lvl['usize'])
        check(U.checksum(blob) ^ lvl['stored'] == 0x4251A3F5, 'levl2057 checksum')
        alt = struct.unpack_from('<16384H', blob, 0)
        check(max(alt) <= 1024, 'levl2057 altitudes within 0..1024')


def main():
    tests = [v for k, v in sorted(globals().items()) if k.startswith('test_')]
    for t in tests:
        print('[%s]' % t.__name__)
        t()
    print()
    if _fails:
        print('%d checks, %d FAILED' % (_ran[0], len(_fails)))
        for f in _fails:
            print('  - %s' % f)
        return 1
    print('%d checks passed' % _ran[0])
    return 0


if __name__ == '__main__':
    sys.exit(main())
