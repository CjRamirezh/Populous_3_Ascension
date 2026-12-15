#!/usr/bin/env python3
"""Extract the AI-script VM's opcode table from D3DPopTB.exe.

The `cpscr###.dat` disassembler in `dump_ai_scripts.py` used to guess where a
DO command's operand list ended: it swallowed words until it hit something that
could only start a statement.  That is a heuristic, and it is self-consistent
by construction -- it can never disagree with itself.  This script replaces it
with the mechanism.

WHAT IS IN THE EXECUTABLE
-------------------------
`ScriptExec` at 0x0048c6b0 is the script interpreter:

    FieldList   = script + 0x2000          ; [script + 0x3100]
    CurrentCode = script + 2               ; [script + 0x3104]  (skips Codes[0])
    if word[CurrentCode] == 0x3fb -> done  ; 1019 SCRIPT_END

Its statement loop reads a token and switches on it (jump table 0x0048c934,
byte map 0x0048c948, covering tokens 1005..1026).  The `DO` case calls the
command dispatcher at 0x0048cc60:

    edx = CurrentCode; edx += 2; CurrentCode = edx   ; step onto the command
    cx  = word[edx]                                  ; the command token
    eax = cx - 0x404                                 ; 1028
    if eax > 0xc3 -> default                         ; 196 commands
    jmp [eax*4 + 0x0048e770]                         ; the jump table

Each handler advances CurrentCode once per word it consumes and must leave it
pointing at the NEXT statement's first token, because the loop tail
(0x0048c8ff) re-reads the token AT CurrentCode without advancing.  So

    advances (from dispatcher entry) = 1 (command token) + arity + 1
    arity = advances - 2

This script walks each handler's control-flow graph, counting the advances.

USAGE
    tools/extract_ai_opcodes.py <path-to-D3DPopTB.exe> [-o tools/ai_opcodes.json]

Needs `capstone` and `pefile`, and the original executable, so it is a
developer tool: its OUTPUT (`tools/ai_opcodes.json`) is committed and is what
the disassembler and the tests read.
"""

import argparse
import bisect
import json
import os
import struct
import sys

CC = 0x3104              # SCRIPTINFO.CurrentCode
FIELDLIST = 0x3100       # SCRIPTINFO.FieldList
CMD_BASE = 0x404         # 1028 -- first DO-command token
NCMD = 196

# Anchors, each verified against a byte signature before use (see verify()).
SCRIPT_EXEC = 0x0048c6b0
DISPATCH = 0x0048cc60
BOUNDS_JA = 0x0048cc87   # `ja default` guarding the switch
SWITCH_JMP = 0x0048cc8d  # `jmp [eax*4 + TABLE]`
TABLE = 0x0048e770
DEFAULT = 0x0048e763     # the switch's default arm: consume nothing, return
EVAL_FIELD = 0x0048f350  # EvalField(player, script, FIELDINFO*) -> SLONG
TOKEN_LO, TOKEN_HI = 1000, 1300   # the language's token range

SIGNATURES = {
    # (va, expected bytes) -- if any of these fails the addresses above do not
    # describe this executable and nothing else in here can be trusted.
    DISPATCH: bytes.fromhex('53568b7424105755'),
    SWITCH_JMP: bytes.fromhex('ff248570e74800'),
    BOUNDS_JA: bytes.fromhex('0f87d61a0000'),
    SCRIPT_EXEC: bytes.fromhex('5356'),
}

# Handlers the CFG walk cannot fold on its own.  Each is resolved by reading
# the code; the reason is recorded so the claim can be re-checked.
MANUAL = {
    1083: (6, "shared helper 0x004929c0; its third argument (pushed as 1 by "
              "handler 0x0048cff3) gates `cmp [esp+0x28],1 / jle` so the "
              "second operand is skipped. NOT confirmed by data: this command "
              "appears in no shipped script."),
    1084: (7, "same helper 0x004929c0, third argument pushed as 2 by handler "
              "0x0048d00d, so the extra operand IS read."),
    1092: (4, "helper 0x00490440 fills a 4-dword local array: `lea edi,"
              "[esp+0xc]` ... `lea eax,[esp+0x1c]; cmp edi,eax; jae exit`, "
              "i.e. 0x10 bytes / 4 = 4 operands."),
    1093: (4, "helper 0x00492090 loads an explicit counter `mov ebx,4`."),
}


# The operand slots the kind walk leaves `unclassified` -- 58 of 261 -- read
# off each handler by hand (2026-10-20, docs/formats/ai-scripts.md "The 58
# unclassified slots").  Keyed token -> {operand index: (how, role, va)}.
# `how` is HOW the handler reads the word, which is what an interpreter needs:
#   eval      Fields[w] through EvalField (0x0048f350) -- an ordinary value;
#             the walk lost it inside a helper's loop or a forked callee.
#   player    a raw word in BLUE..GREEN (0x45e..0x461) is the tribe index
#             `w - 0x45e`; any other word goes through EvalField.
#   symbol    EvalField, AND the handler switches on the raw Fields[w].Value
#             (an INTERNAL symbol index such as 0x4a0 INT_BURN) to decide
#             what kind of thing the value names.
#   token     compared raw against language tokens, never evaluated.
#   dest      Fields[w].Value used directly as a UserVars slot and WRITTEN
#             (`mov [script + slot*4 + 0x3000], r`); its Type is not checked.
#   raw_value Fields[w].Value read raw, never EvalField, Type not checked.
# This table does not change `operands` (the walk's honest output); it adds a
# `decoded` list beside it.  `extract()` refuses an entry for a slot the walk
# DID classify, so the two can never silently disagree.
DECODED = {
    # -- query destinations: 28 commands, one slot each except 1191 -------
    1068: {3: ("dest", "people in marker", 0x00492680)},
    1076: {2: ("dest", "byte player+0xc26+spell (spells cast)", 0x00492790)},
    1077: {2: ("dest", "one-off charges, byte 0x96071e+0x38*p+spell & 0xf",
               0x00492860)},
    1085: {1: ("dest", "altitude at marker", 0x00492920)},
    1098: {2: ("dest", "1 if the availability state is 2 or 3", 0x00492500)},
    1106: {5: ("dest", "(dx+dy)/2 to the first BUILT building of that model "
               "within 2*r per axis, 0 if none", 0x00492240)},
    1122: {4: ("dest", "NAV_CHECK result", 0x00491db0)},
    1129: {0: ("dest", "blue player+0x93d & 0x200 (0 or 512, NOT 0/1)",
               0x004f2a40)},
    1130: {3: ("dest", "things type 10/model 10 in the (2r+1)^2 square",
               0x004f2980)},
    1131: {2: ("dest", "byte +0x6b of the first type 6/model 6 thing on the "
               "cell, else 0", 0x004f2900)},
    1135: {0: ("dest", "1 if the shaman exists, +0xaf==0, and no live ATTACK "
               "(type 0x14) task slot holds her", 0x004f2840)},
    1139: {0: ("dest", "word[0x89c6c1] == 2", 0x0048d714)},
    1145: {0: ("dest", "blue player+0x93d bit 10", 0x0048d81f)},
    1146: {0: ("dest", "blue shaman +0x7a & 0x80 (0 if no shaman)",
               0x0048d860)},
    1149: {0: ("dest", "blue player+0x93d bit 11", 0x0048d901)},
    1150: {0: ("dest", "blue player+0x93d bit 12", 0x0048d942)},
    1155: {0: ("dest", "blue's type-9 things with +0x92 == 0", 0x004f2720)},
    1156: {0: ("dest", "blue people flagged +0xc&0x800000 standing on a "
               "building whose BLDG flags & 0x20, subtype != 4", 0x004f2670)},
    1157: {0: ("dest", "blue player+0x93d bit 13", 0x0048dada)},
    1160: {0: ("dest", "blue people in state 0x0a/0x21 whose order is "
               "command type 6 (build)", 0x004f25f0)},
    1167: {1: ("dest", "word player+0xa1d", 0x00490fa0)},
    1168: {1: ("dest", "people of that tribe in state 0x17", 0x004913f0)},
    1191: {0: ("dest", "blue player+0x93d >> 31", 0x00490ed0),
           1: ("dest", "byte [0x98cecc], written ONLY if operand 1 != 0",
               0x00490ed0),
           2: ("dest", "byte [0x98cecd], written ONLY if operand 1 != 0",
               0x00490ed0)},
    1192: {1: ("dest", "word player+0xa37", 0x00490e40)},
    1194: {3: ("dest", "1 if that tribe's shaman is in the (2r+1)^2 square "
               "round the marker", 0x004f5300)},
    1202: {0: ("dest", "([0x96a860]&1) && [0x96a85c]==0", 0x004a5ec0)},
    1219: {0: ("dest", "word 0x683bae+0x2d*cur, 0 if no current message",
               0x0048e5f9)},
    1223: {0: ("dest", "[0x8922e8] != 0", 0x00499960)},
    # -- the rest ---------------------------------------------------------
    1081: {0: ("raw_value", "player+0x5a8 = (short)Fields[w].Value",
               0x0048cf50)},
    1083: {0: ("eval", "marker", 0x004929c0),
           1: ("eval", "count 1 (brave), clamped 0..100", 0x004e6470),
           2: ("eval", "count 2 (warrior), clamped 0..100", 0x004e6470),
           3: ("eval", "count 3 (firewarrior), clamped 0..100", 0x004e6470),
           4: ("eval", "count 4 (preacher), clamped 0..100", 0x004e6470),
           5: ("token", "GUARD_NORMAL->0, GUARD_WITH_GHOSTS->1, else the "
               "THIRD count's value", 0x00492aed)},
    1084: {0: ("eval", "marker A", 0x004929c0),
           1: ("eval", "marker B", 0x004929c0),
           2: ("eval", "count 1 (brave), clamped 0..100", 0x004e6470),
           3: ("eval", "count 2 (warrior), clamped 0..100", 0x004e6470),
           4: ("eval", "count 3 (firewarrior), clamped 0..100", 0x004e6470),
           5: ("eval", "count 4 (preacher), clamped 0..100", 0x004e6470),
           6: ("token", "GUARD_NORMAL->0, GUARD_WITH_GHOSTS->1, else the "
               "THIRD count's value", 0x00492aed)},
    1092: {k: ("eval", "SET_MARKER_ENTRY index, -1 = none", 0x00490440)
           for k in range(4)},
    1093: {k: ("eval", "SET_MARKER_ENTRY index, -1 = none", 0x00492090)
           for k in range(4)},
    1142: {0: ("eval", "button id, table 0x5ae448", 0x00491810),
           1: ("token", "ON / OFF", 0x00491810)},
    1144: {0: ("player", "tribe", 0x004916f0),
           1: ("symbol", "spell (0x4a0-0x4b0, 0x4db-0x4de) or building "
               "(0x4b7-0x4be, 0x4c2, 0x4c4) symbol", 0x004916f0)},
    1163: {0: ("player", "tribe", 0x00491570),
           1: ("symbol", "spell or building symbol, as GIVE_PLAYER_SPELL",
               0x00491570)},
}


# --------------------------------------------------------------------------
class Img:
    def __init__(self, path):
        import pefile
        pe = pefile.PE(path, fast_load=True)
        self.base = pe.OPTIONAL_HEADER.ImageBase
        with open(path, 'rb') as fh:
            self.data = fh.read()
        self.secs = []
        for s in pe.sections:
            self.secs.append((s.Name.decode().rstrip('\x00'),
                              self.base + s.VirtualAddress,
                              max(s.Misc_VirtualSize, s.SizeOfRawData),
                              s.PointerToRawData, s.SizeOfRawData))

    def va2off(self, va):
        for _, sva, vsz, raw, rsz in self.secs:
            if sva <= va < sva + vsz:
                d = va - sva
                return raw + d if d < rsz else None
        return None

    def read(self, va, n):
        o = self.va2off(va)
        return self.data[o:o + n] if o is not None else None

    def u32(self, va):
        b = self.read(va, 4)
        return struct.unpack('<I', b)[0] if b and len(b) == 4 else None

    def text(self):
        for n, sva, _, raw, rsz in self.secs:
            if n == '.text':
                return sva, self.data[raw:raw + rsz]
        raise RuntimeError('no .text')


class Walker:
    """Counts CurrentCode advances along every path through a handler."""

    def __init__(self, img):
        import capstone
        self.img = img
        self.X = capstone.x86
        self.cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
        self.cs.detail = True
        self._ins = {}
        self._fn = {}
        self._fnset = {}
        self.fork_calls = False
        # operand typing: position -> what the handler does with that word
        self.collect = False
        self.sig = {}
        self.sva, self.blob = img.text()
        self.cc_sites = self._sites(CC)
        self.funcs = self._call_targets()

    def note(self, pos, kind, val=None):
        s = self.sig.setdefault(pos, {'value': False, 'enum': set()})
        if kind == 'value':
            s['value'] = True
        else:
            s['enum'].add(val)

    # -- static index ----------------------------------------------------
    def _sites(self, disp):
        pat = struct.pack('<I', disp)
        out, i = [], self.blob.find(pat)
        while i >= 0:
            out.append(self.sva + i)
            i = self.blob.find(pat, i + 1)
        return out

    def _call_targets(self):
        out = set()
        b, sva = self.blob, self.sva
        for i in range(len(b) - 5):
            if b[i] == 0xE8:
                t = sva + i + 5 + struct.unpack('<i', b[i + 1:i + 5])[0]
                if sva <= t < sva + len(b):
                    out.add(t)
        return sorted(out)

    def touches_cc(self, fn):
        k = bisect.bisect_right(self.funcs, fn)
        end = self.funcs[k] if k < len(self.funcs) else self.sva + len(self.blob)
        lo = bisect.bisect_left(self.cc_sites, fn)
        return lo < len(self.cc_sites) and self.cc_sites[lo] < end

    def ins(self, va):
        i = self._ins.get(va)
        if i is None:
            off = self.img.va2off(va)
            if off is None:
                return None
            try:
                i = next(self.cs.disasm(self.img.data[off:off + 16], va))
            except StopIteration:
                return None
            self._ins[va] = i
        return i

    def rname(self, r):
        return self.cs.reg_name(r) if r else None

    def _is_cc(self, op):
        return (op.type == self.X.X86_OP_MEM and op.mem.disp == CC
                and op.mem.index == 0)

    # -- the walk --------------------------------------------------------
    def walk(self, entry, redirect=None, skip=(), depth=0, budget=None,
             seen_fn=(), pos0=0):
        X = self.X
        redirect = redirect or {}
        skip = set(skip)
        budget = budget if budget is not None else [400000]
        rets, unknown = set(), []
        stack = [(entry, pos0, {})]
        seen = set()
        while stack:
            va, pos, regs = stack.pop()
            while True:
                budget[0] -= 1
                if budget[0] <= 0:
                    unknown.append(('budget', va))
                    return rets, unknown
                if (va, pos) in seen:
                    break
                seen.add((va, pos))
                if va in redirect:
                    va = redirect[va]
                    continue
                ins = self.ins(va)
                if ins is None:
                    unknown.append(('nodis', va))
                    break
                if va in skip:            # force a conditional not-taken
                    va += ins.size
                    continue
                m, ops, nxt = ins.mnemonic, ins.operands, va + ins.size

                # An operand this handler compares against language tokens is
                # an ENUM (ON/OFF, a tribe colour, ATTACK_MARKER...), not a
                # constant-pool index.
                if (self.collect and m == 'cmp' and len(ops) == 2
                        and ops[1].type == X.X86_OP_IMM
                        and TOKEN_LO <= ops[1].imm <= TOKEN_HI):
                    self.note(pos, 'enum', ops[1].imm)

                if m == 'ret':
                    rets.add(pos)
                    break
                if m == 'int3':
                    unknown.append(('int3', va))
                    break
                if m == 'nop':
                    va = nxt
                    continue

                if m == 'mov' and len(ops) == 2:
                    d, s = ops
                    if d.type == X.X86_OP_REG and self._is_cc(s):
                        regs[self.rname(d.reg)] = (pos, 0)
                    elif self._is_cc(d) and s.type == X.X86_OP_REG:
                        v = regs.get(self.rname(s.reg))
                        if v:
                            pos = v[0] + v[1]
                        else:
                            unknown.append(('store-untracked', va))
                    elif d.type == X.X86_OP_REG:
                        if (s.type == X.X86_OP_REG and d.size == 4
                                and s.size == 4):
                            regs[self.rname(d.reg)] = regs.get(
                                self.rname(s.reg))
                        else:
                            regs.pop(self.rname(d.reg), None)
                    va = nxt
                    continue

                if m == 'add' and len(ops) == 2:
                    d, s = ops
                    if self._is_cc(d) and s.type == X.X86_OP_IMM:
                        if s.imm % 2:
                            unknown.append(('odd-add', va))
                        pos += s.imm // 2
                    elif d.type == X.X86_OP_REG and s.type == X.X86_OP_IMM:
                        v = regs.get(self.rname(d.reg))
                        if v and s.imm % 2 == 0:
                            regs[self.rname(d.reg)] = (v[0], v[1] + s.imm // 2)
                        else:
                            regs.pop(self.rname(d.reg), None)
                    elif d.type == X.X86_OP_REG:
                        regs.pop(self.rname(d.reg), None)
                    va = nxt
                    continue

                if m == 'lea' and len(ops) == 2:
                    d, s = ops
                    v = None
                    if (s.type == X.X86_OP_MEM and s.mem.index == 0
                            and s.mem.base and s.mem.disp % 2 == 0):
                        b = regs.get(self.rname(s.mem.base))
                        if b:
                            v = (b[0], b[1] + s.mem.disp // 2)
                    if v:
                        regs[self.rname(d.reg)] = v
                    else:
                        regs.pop(self.rname(d.reg), None)
                    va = nxt
                    continue

                if m == 'call':
                    if (self.collect and ops
                            and ops[0].type == X.X86_OP_IMM
                            and ops[0].imm == EVAL_FIELD):
                        # the operand at this position is pushed through
                        # EvalField, so it is a constant-pool index
                        self.note(pos, 'value')
                        va = nxt
                        continue
                    if (self.collect and ops
                            and ops[0].type == X.X86_OP_IMM):
                        # a helper that consumes operands does its reads in
                        # its own body; walk it inline so they land on the
                        # right positions
                        d = self.call_delta(ops[0].imm, depth, budget, seen_fn)
                        if d:
                            self.walk(ops[0].imm, depth=depth + 1,
                                      budget=budget,
                                      seen_fn=seen_fn + (ops[0].imm,),
                                      pos0=pos)
                    if ops and ops[0].type == X.X86_OP_IMM:
                        if self.fork_calls:
                            ds = sorted(
                                x for x in self.call_deltas(
                                    ops[0].imm, depth, budget, seen_fn)
                                if x is not None)
                            if not ds:
                                unknown.append(('call', va, ops[0].imm))
                                break
                            for extra in ds[1:]:
                                r2 = dict(regs)
                                for r in ('eax', 'ecx', 'edx'):
                                    r2.pop(r, None)
                                stack.append((nxt, pos + extra, r2))
                            pos += ds[0]
                        else:
                            d = self.call_delta(ops[0].imm, depth, budget,
                                                seen_fn)
                            if d is None:
                                unknown.append(('call', va, ops[0].imm))
                            else:
                                pos += d
                    else:
                        unknown.append(('indirect-call', va))
                    for r in ('eax', 'ecx', 'edx'):
                        regs.pop(r, None)
                    va = nxt
                    continue

                if m == 'jmp':
                    if ops and ops[0].type == X.X86_OP_IMM:
                        va = ops[0].imm
                        continue
                    unknown.append(('indirect-jmp', va))
                    break

                if m.startswith('j'):
                    if ops and ops[0].type == X.X86_OP_IMM:
                        stack.append((ops[0].imm, pos, dict(regs)))
                        va = nxt
                        continue
                    unknown.append(('indirect-jcc', va))
                    break

                if (ops and ops[0].type == X.X86_OP_REG
                        and m not in ('cmp', 'test', 'push')):
                    regs.pop(self.rname(ops[0].reg), None)
                va = nxt
        return rets, unknown

    def call_delta(self, tgt, depth, budget, seen_fn):
        if tgt in self._fn:
            return self._fn[tgt]
        if not self.touches_cc(tgt):
            return 0
        if depth > 8 or tgt in seen_fn:
            return None
        # A sub-walk purely to price the call must NOT record operand
        # signals: it starts at position 0, so anything it noted would land
        # on the wrong operand.
        save, self.collect = self.collect, False
        rets, unknown = self.walk(tgt, depth=depth + 1, budget=budget,
                                  seen_fn=seen_fn + (tgt,))
        self.collect = save
        d = next(iter(rets)) if (not unknown and len(rets) == 1) else None
        self._fn[tgt] = d
        return d

    def call_deltas(self, tgt, depth, budget, seen_fn):
        """Every advance `tgt` can produce.  Used by the second pass, which
        forks rather than giving up when a callee is not single-valued."""
        if tgt in self._fnset:
            return self._fnset[tgt]
        if not self.touches_cc(tgt):
            return {0}
        if depth > 8 or tgt in seen_fn:
            return {None}
        self._fnset[tgt] = {None}          # break recursion
        save, self.collect = self.collect, False
        rets, unknown = self.walk(tgt, depth=depth + 1, budget=budget,
                                  seen_fn=seen_fn + (tgt,))
        self.collect = save
        out = set(rets)
        if unknown or not out:
            out.add(None)
        self._fnset[tgt] = out
        return out


# --------------------------------------------------------------------------
def verify(img):
    for va, sig in SIGNATURES.items():
        got = img.read(va, len(sig))
        if got != sig:
            raise SystemExit(
                'signature check failed at 0x%08x: expected %s, got %s.\n'
                'This is not the executable these offsets were derived from.'
                % (va, sig.hex(), (got or b'').hex()))


def extract(exe_path):
    img = Img(exe_path)
    verify(img)
    w = Walker(img)
    cmds, unresolved = {}, []
    for i in range(NCMD):
        tok = CMD_BASE + i
        h = img.u32(TABLE + i * 4)
        if h == DEFAULT:
            cmds[tok] = dict(handler=h, arity=None, source='unimplemented')
            continue
        rets, unknown = w.walk(DISPATCH, redirect={SWITCH_JMP: h},
                               skip={BOUNDS_JA})
        if len(rets) == 1 and not unknown:
            cmds[tok] = dict(handler=h, arity=next(iter(rets)) - 2,
                             source='cfg')
            continue
        # Second pass: a callee that is not single-valued makes the first pass
        # give up.  Fork over its possible advances instead; if every path
        # still lands on the same count the answer is just as sound.
        w.fork_calls = True
        rets2, unknown2 = w.walk(DISPATCH, redirect={SWITCH_JMP: h},
                                 skip={BOUNDS_JA})
        w.fork_calls = False
        if len(rets2) == 1:
            cmds[tok] = dict(handler=h, arity=next(iter(rets2)) - 2,
                             source='cfg-fork')
        elif tok in MANUAL:
            a, why = MANUAL[tok]
            cmds[tok] = dict(handler=h, arity=a, source='manual', note=why)
        else:
            cmds[tok] = dict(handler=h, arity=None, source='unresolved')
            unresolved.append(tok)

    # Second product: what each operand IS.  A word the handler pushes through
    # EvalField is a constant-pool index; a word it compares against language
    # tokens is an enum (ON/OFF, a tribe colour, ATTACK_MARKER...).  Both are
    # unambiguous instruction patterns, and the corpus can falsify them --
    # see docs/formats/ai-scripts.md.
    for i in range(NCMD):
        tok = CMD_BASE + i
        e = cmds[tok]
        if e['arity'] is None:
            continue
        w2 = Walker(img)
        w2.collect = True
        w2.walk(DISPATCH, redirect={SWITCH_JMP: e['handler']},
                skip={BOUNDS_JA})
        kinds = []
        for k in range(1, e['arity'] + 1):
            s = w2.sig.get(k + 1)
            if s is None:
                kinds.append({'kind': 'unclassified'})
            elif s['enum']:
                kinds.append({'kind': 'enum', 'tokens': sorted(s['enum'])})
            elif s['value']:
                kinds.append({'kind': 'value'})
            else:
                kinds.append({'kind': 'unclassified'})
        e['operands'] = kinds
        if tok in DECODED:
            dec = []
            for k in range(e['arity']):
                d = DECODED[tok].get(k)
                if d is None:
                    dec.append(None)
                    continue
                if kinds[k]['kind'] != 'unclassified':
                    raise SystemExit('DECODED override for token %d operand '
                                     '%d is stale: the walk now says %s'
                                     % (tok, k, kinds[k]['kind']))
                dec.append({'how': d[0], 'role': d[1], 'va': d[2]})
            e['decoded'] = dec
    for tok, (a, why) in MANUAL.items():
        if cmds.get(tok, {}).get('source') == 'cfg':
            raise SystemExit('MANUAL override for token %d is stale: the CFG '
                             'walk now resolves it to %d'
                             % (tok, cmds[tok]['arity']))
    return dict(
        exe=os.path.basename(exe_path),
        command_base=CMD_BASE,
        command_count=NCMD,
        script_exec=SCRIPT_EXEC,
        dispatch=DISPATCH,
        jump_table=TABLE,
        commands={str(k): v for k, v in sorted(cmds.items())},
        unresolved=unresolved,
    )


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('exe')
    ap.add_argument('-o', '--out', default=None)
    a = ap.parse_args()
    res = extract(a.exe)
    impl = [v for v in res['commands'].values() if v['source'] != 'unimplemented']
    print('%d command slots, %d implemented, %d resolved, %d unresolved'
          % (NCMD, len(impl),
             sum(1 for v in impl if v['arity'] is not None),
             len(res['unresolved'])), file=sys.stderr)
    text = json.dumps(res, indent=1, sort_keys=True)
    if a.out:
        with open(a.out, 'w') as fh:
            fh.write(text + '\n')
        print('-> %s' % a.out, file=sys.stderr)
    else:
        print(text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
