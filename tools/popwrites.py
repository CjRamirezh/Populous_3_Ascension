#!/usr/bin/env python3
"""Every instruction that WRITES a memory location — aligned, and register-aware.

    popwrites.py dump                      # (once) pull Ghidra's listing to LISTING
    popwrites.py 0x89c661 [--size=1] [--bit=0x8]      # a global byte / word / dword
    popwrites.py +0x0c --size=4 [--bit=0x80] [--fn=0x4d2000..0x4d9000]
    popwrites.py reads 0x89c661 [--size=1]           # the READERS instead

WHY THIS EXISTS (CLAUDE.md, "A BYTE-OFFSET SWEEP MUST CHECK INSTRUCTION
BOUNDARIES, AND A 'NO WRITER' FROM A CONSTANT-STORE SEARCH IGNORES REGISTER
STORES"). On 2026-10-21 five "never set" findings fell because the writer
built the value in a register first (`mov al,[x] / or al,4 / mov [x],al`), and
a displacement sweep missed `or [eax*4+0x8a03e4], 0x4000` because it only
checked that some instruction COVERED the bytes. This tool answers both:

  * ALIGNED. It reads Ghidra's own recursive-descent listing of every function
    (`dump` fetches it over the headless server's HTTP API, port 8089, into
    LISTING), so every instruction it sees is one the CPU can execute — no
    linear-sweep desync and no off-by-one decodings. Ghidra's function list
    is NOT the whole program: ~100 KB of .text (813 runs, among them whole
    routines such as 0x49fe70, 0x413150, 0x4de810, reached only by pointer)
    lies outside every function, so `dump` also linear-decodes each uncovered
    non-padding run that decodes cleanly and appends it (fn = the run's start).
    Those rows are capstone's, not Ghidra's: one may be data that decoded.
  * EVERY WRITE, NOT JUST CONSTANT ONES. It lists each instruction whose
    DESTINATION memory operand overlaps the target bytes (MOV/OR/AND/XOR/ADD/
    SUB/INC/DEC/NEG/NOT/shift/rotate/SETcc/BTS/BTR/XCHG/x87 stores/POP), of
    any width, at any base/index form, and classifies the stored value for a
    `--bit` question: SET (an immediate that has the bit), CLEAR, KEEP (an
    AND/OR/XOR immediate that leaves the bit alone), or REG — a register
    source, printed with the preceding instructions so you can trace it.
    REG rows are exactly the ones a constant-store search throws away.
  * POINTER-HELD TARGETS. For a global it also lists every `MOV reg, imm` /
    `LEA reg, [imm]` / `PUSH imm` whose immediate lies within 0x10000 below
    the target (a base address handed to a store-through-register, a memset
    or an fread — the `push 0x89b741` trap) and every REP STOS/MOVS, so bulk
    fills are visible instead of silently absent.

A field question (`+0x0c`) matches ANY base register, so it lists every struct
with a field at that offset. Narrow it with `--fn=lo..hi` or read the rows;
this is a census, not a verdict.
"""
import json
import re
import sys
import urllib.request
import concurrent.futures

LISTING = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/d3d_listing.txt"
GHIDRA = "http://localhost:8089"

SIZES = {"byte": 1, "word": 2, "dword": 4, "qword": 8, "tword": 10}
REG_SIZE = {}
for r in "EAX EBX ECX EDX ESI EDI EBP ESP".split():
    REG_SIZE[r] = 4
for r in "AX BX CX DX SI DI BP SP".split():
    REG_SIZE[r] = 2
for r in "AL AH BL BH CL CH DL DH".split():
    REG_SIZE[r] = 1
WRITERS = {"MOV", "OR", "AND", "XOR", "ADD", "SUB", "ADC", "SBB", "INC", "DEC",
           "NEG", "NOT", "SHL", "SHR", "SAR", "ROL", "ROR", "RCL", "RCR", "SHLD",
           "SHRD", "BTS", "BTR", "BTC", "XCHG", "CMPXCHG", "POP", "MOVSX",
           "FSTP", "FST", "FISTP", "FIST", "FNSTSW", "FSTSW", "FNSTCW", "FSTCW"}
NO_DEST = {"CMP", "TEST", "PUSH", "CALL", "JMP", "LEA", "BT"}


def dump():
    raw = urllib.request.urlopen(GHIDRA + "/list_functions", timeout=60).read().decode("latin1")
    fs = [l.split(" at ")[1].strip() for l in raw.splitlines() if " at " in l]

    def get(a):
        for _ in range(3):
            try:
                return a, urllib.request.urlopen(
                    GHIDRA + "/disassemble_function?address=0x" + a, timeout=60).read().decode("latin1")
            except Exception:
                pass
        raise SystemExit("could not fetch function " + a)

    n = 0
    covered = set()
    with open(LISTING + ".tmp", "w") as out, concurrent.futures.ThreadPoolExecutor(6) as ex:
        for a, t in ex.map(get, fs):
            for line in t.splitlines():
                if line.strip():
                    out.write(a + "\t" + line.strip() + "\n")
                    covered.add(int(line.split(":")[0], 16))
                    n += 1
    print("%d functions, %d instructions from Ghidra" % (len(fs), n))
    fill_gaps(covered)


ODD = {"in", "out", "hlt", "insb", "outsb", "insd", "outsd", "arpl", "into", "les",
       "lds", "aaa", "aas", "daa", "das", "bound", "salc"}


def ghidra_style(mn, op):
    """capstone text -> the listing's spelling (upper-case registers, lower ptr)."""
    op = op.upper()
    for k in ("QWORD", "DWORD", "TBYTE", "XWORD", "WORD", "BYTE"):
        op = op.replace(k + " PTR", k.lower() + " ptr")
    op = op.replace("tbyte ptr", "tword ptr").replace("0X", "0x")
    return mn.upper() + (" " + op if op else "")


def fill_gaps(covered):
    """MEASURED 2026-10-21: Ghidra's function list leaves ~100 KB of real code in
    .text outside any function (456 gaps of 32+ bytes that are not padding —
    e.g. 0x49fe70, 0x413150, 0x4de810 are whole routines with prologues, reached
    only through pointers). A negative read off Ghidra's listing alone is blind
    there. So every uncovered, non-padding run that decodes cleanly is linearly
    disassembled with capstone and appended, tagged with fn = the gap start.
    Data that happens to decode (jump tables, float constants) is appended too:
    a false row costs a glance, a missing one costs a wrong negative."""
    import capstone
    import pefile
    pe = pefile.PE(__import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/D3DPopTB.exe", fast_load=True)
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    extra = gaps = 0
    with open(LISTING + ".tmp", "a") as out:
        for sec in pe.sections:
            if not sec.Characteristics & 0x20000000:
                continue
            lo = pe.OPTIONAL_HEADER.ImageBase + sec.VirtualAddress
            data = sec.get_data()[:sec.Misc_VirtualSize]
            cov = bytearray(len(data))
            for a in (a for a in covered if lo <= a < lo + len(data)):
                i = next(md.disasm(data[a - lo:a - lo + 16], a), None)
                if i:
                    cov[a - lo:a - lo + i.size] = b"\1" * min(i.size, len(data) - (a - lo))
            i, total = 0, sum(cov)
            while i < len(data):
                if cov[i]:
                    i += 1
                    continue
                j = i
                while j < len(data) and not cov[j]:
                    j += 1
                k = i
                while k < j and data[k] in (0xcc, 0x90):
                    k += 1
                if j - k >= 8:
                    ins = list(md.disasm(data[k:j], lo + k))
                    dec = sum(x.size for x in ins)
                    bad = sum(1 for x in ins if x.mnemonic in ODD)
                    if dec >= 0.9 * (j - k) and bad <= max(1, len(ins) // 40):
                        gaps += 1
                        for x in ins:
                            out.write("%08x\t%08x: %s\n" % (lo + k, x.address, ghidra_style(x.mnemonic, x.op_str)))
                            extra += 1
                i = j
            print("  %s: 0x%x bytes, %d covered by Ghidra functions" % (
                sec.Name.rstrip(b"\0").decode(), len(data), total))
    import os
    os.replace(LISTING + ".tmp", LISTING)      # atomic: readers never see a half file
    print("  + %d instructions from %d code-like gaps outside any Ghidra function -> %s" % (extra, gaps, LISTING))


def load():
    rows, seen = [], set()
    for line in open(LISTING):
        fn, rest = line.rstrip("\n").split("\t", 1)
        addr, _, ins = rest.partition(": ")
        a = int(addr, 16)
        if a in seen:          # a chunk shared by two Ghidra functions
            continue
        seen.add(a)
        rows.append((int(fn, 16), a, ins.strip()))
    return rows


def split_ops(s):
    out, depth, cur = [], 0, ""
    for ch in s:
        if ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(cur.strip())
            cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur.strip())
    return out


MEM = re.compile(r"(?:(byte|word|dword|qword|tword|float|double|xword) ptr )?(?:\w\w:)?\[([^\]]*)\]")


def parse_mem(op):
    m = MEM.search(op)
    if not m:
        return None
    size = SIZES.get(m.group(1)) if m.group(1) in SIZES else {"float": 4, "double": 8}.get(m.group(1))
    regs, disp = [], 0
    for term in m.group(2).replace("- ", "+ -").split("+"):
        term = term.strip()
        if not term:
            continue
        if re.fullmatch(r"-?0x[0-9a-fA-F]+|-?\d+", term):
            disp += int(term, 0)
        else:
            regs.append(term)
    return size, regs, disp


def classify(mn, ops, bit):
    if not bit or len(ops) < 2:
        return "" if mn not in ("INC", "DEC", "NEG", "NOT", "POP") else "ARITH"
    src = ops[1]
    try:
        v = int(src, 0)
    except ValueError:
        return "REG"
    if mn == "MOV":
        return "SET" if v & bit else "CLEAR"
    if mn == "OR":
        return "SET" if v & bit else "KEEP"
    if mn == "AND":
        return "KEEP" if v & bit else "CLEAR"
    if mn == "XOR":
        return "TOGGLE" if v & bit else "KEEP"
    if mn in ("BTS", "BTR", "BTC"):
        return {"BTS": "SET", "BTR": "CLEAR", "BTC": "TOGGLE"}[mn] if (1 << v) & bit else "KEEP"
    return "ARITH"


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    opts = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
    if not args:
        sys.exit(__doc__)
    if args[0] == "dump":
        return dump()
    want_reads = args[0] == "reads"
    if want_reads:
        args = args[1:]
    target = args[0]
    field = target.startswith("+")
    off = int(target[1:] if field else target, 0)
    size = int(opts.get("size", "1"), 0)
    bit = int(opts["bit"], 0) if "bit" in opts else 0
    ctx = int(opts.get("ctx", "4"))
    fnlo, fnhi = 0, 1 << 32
    if "fn" in opts:
        lo, hi = opts["fn"].split("..")
        fnlo, fnhi = int(lo, 0), int(hi, 0)
    rows = load()
    hits = 0
    for i, (fn, addr, ins) in enumerate(rows):
        if not (fnlo <= fn < fnhi):
            continue
        mn, _, opstr = ins.partition(" ")
        base_mn = mn.split(".")[0]
        ops = split_ops(opstr)
        if not ops:
            continue
        # the operand that is written (dest) vs read
        cand = []
        if want_reads:
            for k, op in enumerate(ops):
                if k == 0 and base_mn in WRITERS and base_mn not in ("OR", "AND", "XOR", "ADD", "SUB", "INC", "DEC", "ADC", "SBB", "NEG", "NOT", "SHL", "SHR", "SAR", "ROL", "ROR", "XCHG", "BTS", "BTR", "BTC"):
                    continue
                if base_mn == "LEA":
                    continue
                cand.append(op)
        else:
            if base_mn in NO_DEST or base_mn.startswith("J") or base_mn.startswith("FLD") or base_mn.startswith("FI") and base_mn not in ("FIST", "FISTP"):
                pass
            elif base_mn in WRITERS or base_mn.startswith("SET"):
                cand.append(ops[0])
        for op in cand:
            pm = parse_mem(op)
            if not pm:
                continue
            msz, regs, disp = pm
            if msz is None:
                other = [REG_SIZE.get(o) for o in ops if o in REG_SIZE]
                msz = other[0] if other else 4
            absolute = not regs
            if field:
                if absolute:
                    continue
                if any("*" in r for r in regs) and disp > 0x10000:
                    continue      # indexed global array, not a struct field
                lo = disp
            else:
                if disp < 0x10000:
                    continue
                lo = disp
            if lo < off + size and off < lo + msz:
                # --bit is relative to the TARGET's first byte; re-express it
                # in the destination operand's own bit numbering
                sh = 8 * (off - lo)
                dbit = (bit << sh) if sh >= 0 else (bit >> -sh)
                if bit and dbit & ((1 << (8 * msz)) - 1) == 0:
                    continue        # this write overlaps the field but not the bit
                tag = classify(base_mn, ops, dbit) if not want_reads else ""
                print("%08x  fn %08x  %-6s %s" % (addr, fn, tag, ins))
                if tag == "REG" and ctx:
                    for j in range(max(0, i - ctx), i):
                        if rows[j][0] == fn:
                            print("            | %08x %s" % (rows[j][1], rows[j][2]))
                hits += 1
    if not field and not want_reads:
        print("-- base-address loads within --base (default 0x400) below the target (store-through-register / bulk fill candidates):")
        for fn, addr, ins in rows:
            if not (fnlo <= fn < fnhi):
                continue
            mn, _, opstr = ins.partition(" ")
            ops = split_ops(opstr)
            imm = None
            if mn in ("MOV", "PUSH") and ops:
                try:
                    imm = int(ops[-1], 0)
                except ValueError:
                    pass
            elif mn == "LEA" and len(ops) == 2:
                pm = parse_mem(ops[1])
                if pm and not pm[1]:
                    imm = pm[2]
            if imm is not None and off - int(opts.get("base", "0x400"), 0) <= imm <= off:
                print("%08x  fn %08x  BASE   %s" % (addr, fn, ins))
    print("-- %d %s" % (hits, "reads" if want_reads else "writes"))


if __name__ == "__main__":
    main()
