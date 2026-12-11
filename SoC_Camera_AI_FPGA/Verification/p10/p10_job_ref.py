#!/usr/bin/env python3
"""p10_job_ref.py - independent reference model and stimulus generator for the
CSR / sequencer DV testbench tb_p10_job.v (Verification Plan VM-01b; DV lane C,
RTL Plan P8-01b / P8-02b).

Written from Specification v2.4 Appendix D (D.1 descriptor, D.2 parameter
table, D.3 ENGINE CSR, D.5 FAULT_INFO and interrupts, D.11 job model) and
CR-P0-01 / CR-P0-07 / CR-P0-10 only (INTERFACE.md only as a convenience copy of
the CSR map).  It was NOT derived from the RTL, from the RTL author's
testbenches or from the lane report.  Standard library only.

What it does
  * implements a node-level behavioural model of the job engine (what a
    conforming engine must do for a JOB_SUBMIT: chain following from
    START_NODE, the order CRC -> DECODE -> DEP -> OWNER -> DISPATCH -> COMMIT of
    the Spec lifecycle, scoreboard clear/set rules of D.11, fault causes and
    slots of D.5, weight-reload expectation of R-EX-02);
  * labels every job with the outcome the model derives, using three classes:
        strict   the Spec states it - the TB fails on a mismatch
        soft     the Spec implies it (source/type fields of causes whose
                 emitter is not a CSR block) - the TB only WARNs
        unknown  the Spec is silent (e.g. done bit of a node that faulted
                 before it was dispatched) - masked out, the TB only OBSERVEs
  * writes the script / trace memories that the Verilog testbench plays
    (+SUITEn=<prefix> reads <prefix>.scr, <prefix>.trc and <prefix>.cnt, all $readmemh text).

Script record = 24 x 32-bit words (word 0 = opcode):
  OP_SUBMIT  1 job_id 2 kind(0 DONE,1 FAULT,2 NO_START) 3 FAULT_INFO 4 strict mask 5/6 soft value/mask
             7/8 trace offset/length 9 CUR_NODE (bit 8 = compare) 10 IRQ_STATUS value|mask<<8 11 flags
             (bit0 START_NODE rejected, bit1 check CYCLES) 12-14 done[83:0] after 15-17 known mask
             18-20 done[83:0] before 21 timeout
  OP_WRREG   1 address 2 data              OP_PATCH 1 {via_apb<<16, is_param<<8, index} 2-5 data[127:0]
  OP_ENV     1 rdy_mode 2 rdy_dly 3 nd_dly 4 ret_mode 5 ret_dly 6 ep_period 7 ep_count 8 own_mode 9 own_dly
             10 q_mode 11 q_dly 12 wl_dly 13 inj_k 14 inj_dly 15 inj_code 16 wlerr_k 17 wlerr_dly
             18 hang_kind(1 node_done,2 output_retired,3 reload,4 owner,5 quiescent) 19 hang_k
  OP_SRESET  -    OP_RDCHK 1 address 2 expected 3 mask    OP_WAIT 1 cycles    OP_W1C 1 value
  OP_ABORT   1 job_id 2 delay 3 gap (JOB_SUBMIT, SOFT_RESET `delay` cycles later, `gap` cycles before returning)
Trace word = {reload_exp[9:8] (0 none, 1 exactly one, 2 do not care), node[7:0]}.

Usage
  p10_job_ref.py gen --out <dir> [--seed N] [--random-jobs M] [--bundle-hex-dir D]
  p10_job_ref.py selftest [--bundle-hex-dir D]

Exit status: 0 ok, 1 self-check failed, 2 usage/input error.
"""
import argparse
import os
import random
import sys

sys.dont_write_bytecode = True

# ----------------------------------------------------------------------------
# Spec constants
# ----------------------------------------------------------------------------
N_NODES = 84
MODEL_FIRST = (0, 47, 60, 72)
MODEL_LEN = (47, 13, 12, 12)
SPEC_WROW = (0, 1018, 1198, 1347)                        # Spec D.3 / D.10
SPEC_WPARAM = (0x5FA00, 0x67140, 0x694B0, 0x6B3A0)       # Spec D.3

A_CTRL, A_STATUS, A_IRQ_ST, A_JOB_DESC, A_SUBMIT = 0x004, 0x008, 0x00C, 0x010, 0x014
A_DONE_ID, A_FAULT, A_CYCLES = 0x018, 0x01C, 0x020
A_PROG_COUNT, A_CUR, A_SB0, A_SB1, A_SB2, A_OWNER = 0x054, 0x058, 0x05C, 0x060, 0x064, 0x068
A_WDOG, A_IRQ_MASK = 0x06C, 0x074
A_HOST_STAT = 0x088
A_WROW, A_WPARAM = 0x090, 0x094

RECW = 24
OP_END, OP_SUBMIT, OP_WRREG, OP_PATCH, OP_ENV, OP_SRESET, OP_RDCHK, OP_WAIT, OP_W1C, \
    OP_ABORT, OP_NOTE = range(11)
NONE32 = 0xFFFFFFFF

KIND_DONE, KIND_FAULT, KIND_NOSTART = 0, 1, 2

# FAULT_INFO source/type per cause as implied by Spec D.5 (emitter column and the
# source/type legends).  strict = the emitter is a CSR block (Spec table: "CSR ...").
SRC_TYPE = {0x01: (2, 0), 0x02: (2, 0), 0x03: (2, 0), 0x04: (2, 2), 0x05: (2, 1),
            0x06: (2, 1), 0x07: (1, 2), 0x08: (3, None), 0x09: (0, None),
            0x0A: (0, None), 0x0B: (None, 3)}
STRICT_ST = (0x01, 0x02, 0x03, 0x05)


class Ambiguous(Exception):
    """The Spec does not define the outcome of this job; the generator must not emit it."""


# ----------------------------------------------------------------------------
# Spec D.1 / D.2 encoders and decoders
# ----------------------------------------------------------------------------
def crc8(v, nbits=120):
    """CRC-8, poly 0x07, init 0xFF, MSB first, no reflection, no final XOR (Spec D.1 note 1)."""
    c = 0xFF
    for i in range(nbits - 1, -1, -1):
        b = ((v >> i) & 1) ^ (c >> 7)
        c = (c << 1) & 0xFF
        if b:
            c ^= 0x07
    return c


def pack_desc(node_id=0, layer=0, op=0, profile=0, flags=0, sa=0, da=0, dep_a=0xFF, dep_b=0xFF,
              sb=0, pidx=0, C=1, H=1, W=1, Kf=0, G=1, tile=1, nxt=0xFF, crc=None):
    d = 0
    d |= (node_id & 0xFF) << 120
    d |= (layer & 0xFF) << 112
    d |= (op & 0xF) << 108
    d |= (profile & 0xF) << 104
    d |= (flags & 0xFF) << 96
    d |= (sa & 1) << 95
    d |= (da & 1) << 94
    d |= (dep_a & 0xFF) << 86
    d |= (dep_b & 0xFF) << 78
    d |= (sb & 1) << 77
    d |= (pidx & 0xFF) << 69
    d |= (C & 0xFF) << 56
    d |= (H & 0x3FF) << 46
    d |= (W & 0x3FF) << 36
    d |= (Kf & 0x3F) << 30
    d |= (G & 0xF) << 26
    d |= (tile & 0x3FF) << 16
    d |= (nxt & 0xFF) << 8
    d |= crc8(d >> 8) if crc is None else (crc & 0xFF)
    return d


def decode_desc(d):
    def f(hi, lo):
        return (d >> lo) & ((1 << (hi - lo + 1)) - 1)
    return dict(node_id=f(127, 120), layer=f(119, 112), op=f(111, 108), profile=f(107, 104),
                flags=f(103, 96), sa=f(95, 95), da=f(94, 94), dep_a=f(93, 86), dep_b=f(85, 78),
                sb=f(77, 77), pidx=f(76, 69), C=f(63, 56), H=f(55, 46), W=f(45, 36),
                Kf=f(35, 30), G=f(29, 26), tile=f(25, 16), nxt=f(15, 8), crc=f(7, 0))


def refix(d):
    """Recompute the CRC of a descriptor image (keeps every other bit)."""
    d &= ~0xFF
    return d | crc8(d >> 8)


def pack_param(w0, w1, w2, w3):
    return (w3 << 96) | (w2 << 64) | (w1 << 32) | w0


def param_w2(p):
    return (p >> 64) & 0xFFFFFFFF


def model_of(n):
    for m in (3, 2, 1, 0):
        if n >= MODEL_FIRST[m]:
            return m
    return 0


def build_fi(cause, slot, src, typ):
    return ((typ & 3) << 13) | ((slot & 7) << 10) | ((src & 3) << 8) | (cause & 0xFF)


# ----------------------------------------------------------------------------
# Behavioural model
# ----------------------------------------------------------------------------
class JobSpec(object):
    def __init__(self, job_id, jobdesc, wrow, wparam, inject=None):
        self.job_id = job_id
        self.jobdesc = jobdesc          # value written to JOB_DESC (bits [15:10] may carry garbage)
        self.wrow = wrow                # value written to WROW_BASE
        self.wparam = wparam
        self.inject = inject            # (kind, k, code) or None


class Outcome(object):
    def __init__(self, kind):
        self.kind = kind
        self.fi, self.fi_mask = 0, 0x7FFF      # strict FAULT_INFO compare
        self.soft_val, self.soft_mask = 0, 0   # soft compare (WARN only)
        self.trace = []                        # [(node, reload_exp)]
        self.cur = None                        # expected CUR_NODE (strict) or None
        self.irq_val, self.irq_mask = 0, 0
        self.done_before = 0
        self.done_after = 0
        self.done_known = (1 << N_NODES) - 1
        self.start_rejected = False
        self.cause = 0
        self.dispatched_fault = False


class Sim(object):
    """Node level model of the CSR job engine (Spec D.1-D.3, D.5, D.11)."""

    def __init__(self):
        self.desc = [None] * N_NODES
        self.par = [None] * N_NODES
        self.hard_reset()

    def hard_reset(self):
        self.prog_count = 84
        self.enable = 0
        self.fault = None                  # (fi, fi_mask, soft_val, soft_mask)
        self.done = [0] * N_NODES
        self.unknown = 0
        self.key = ('INVALID',)
        self.watchdog = 4096
        self.regs = {'jobdesc': 0, 'wrow': 0, 'wparam': 0}

    def soft_reset(self):
        self.fault = None
        self.done = [0] * N_NODES
        self.unknown = 0
        self.key = ('INVALID',)

    def done_int(self):
        v = 0
        for i, b in enumerate(self.done):
            if b:
                v |= 1 << i
        return v

    def known_int(self):
        return ((1 << N_NODES) - 1) & ~self.unknown

    def apply_wr(self, addr, data):
        if addr == A_CTRL:
            self.enable = data & 1
        elif addr == A_PROG_COUNT:
            self.prog_count = min(max(data & 0xFF, 1), 84)
        elif addr == A_WDOG:
            self.watchdog = max(data, 1)
        elif addr == A_JOB_DESC:
            self.regs['jobdesc'] = data & 0xFFFF03FF
        elif addr == A_WROW:
            self.regs['wrow'] = data & 0xFFF
        elif addr == A_WPARAM:
            self.regs['wparam'] = data & 0xFFFFF

    # ------------------------------------------------------------------
    def _fault(self, js, cause, node, dispatched, done, unknown, trace, key, commit,
               start_rejected=False, soft_code=None):
        out = Outcome(KIND_FAULT)
        out.cause = cause
        out.dispatched_fault = dispatched
        slot = node & 7
        src, typ = SRC_TYPE[cause] if cause in SRC_TYPE else (None, None)
        if cause in STRICT_ST:
            out.fi = build_fi(cause, slot, src, typ)
            out.fi_mask = 0x7FFF
        else:
            out.fi = build_fi(cause, slot, 0, 0)
            out.fi_mask = 0x1CFF                       # cause + slot
            sv = 0
            sm = 0
            if src is not None:
                sv |= src << 8
                sm |= 3 << 8
            if typ is not None:
                sv |= typ << 13
                sm |= 3 << 13
            out.soft_val, out.soft_mask = sv, sm
        if soft_code == 0:                              # node_fault with ext_fault_code 0: cause unspecified
            out.fi_mask = 0x1C00
            out.soft_val, out.soft_mask = build_fi(0x0B, 0, 0, 3) & 0x60FF, 0x60FF
            out.cause = 0
        out.trace = list(trace)
        out.cur = None if start_rejected else node
        out.start_rejected = start_rejected
        out.irq_val = 0x02 | (0x40 if cause == 0x04 else 0)
        out.irq_mask = 0x43
        if not dispatched:
            unknown |= 1 << node
        out.done_after = sum(1 << i for i, b in enumerate(done) if b)
        out.done_known = ((1 << N_NODES) - 1) & ~unknown
        if commit:
            self.done = list(done)
            self.unknown = unknown
            self.fault = (out.fi, out.fi_mask, out.soft_val, out.soft_mask)
            self.key = key
        return out

    def eval_job(self, js, commit=True):
        done = list(self.done)
        unknown = self.unknown
        key = self.key
        before = self.done_int()
        gate = None
        if not self.enable or js.job_id == 0:
            gate = 'dropped'
        elif self.fault is not None:
            gate = 'latched'
        if gate:
            out = Outcome(KIND_NOSTART)
            if self.fault is not None:
                out.fi, out.fi_mask, out.soft_val, out.soft_mask = self.fault
            out.done_before = before
            out.done_after = before
            out.done_known = self.known_int()
            return out
        start = js.jobdesc & 0xFF
        if start >= self.prog_count:
            # no node is touched: the scoreboard keeps every bit
            out = self._fault(js, 0x01, start, True, done, unknown, [], key, commit,
                              start_rejected=True)
            out.done_before = before
            out.done_after = before
            out.done_known = self.known_int()
            return out
        wrow = js.wrow & 0xFFF
        inj = js.inject
        node = start
        trace = []
        while True:
            if len(trace) > 300:
                raise RuntimeError("generator produced a looping chain")
            d = self.desc[node]
            dec = decode_desc(d)
            done[node] = 0                               # cleared when the node starts executing
            if crc8(d >> 8) != dec['crc']:
                out = self._fault(js, 0x03, node, False, done, unknown, trace, key, commit)
                out.done_before = before
                return out
            nxt = dec['nxt']
            v1 = (dec['op'] > 6 or dec['profile'] > 7 or
                  (nxt != 0xFF and (nxt >= self.prog_count or nxt == node)))
            if dec['G'] == 0:
                raise Ambiguous("G=0")
            v2 = (dec['C'] == 0 or dec['C'] > 128 or dec['H'] == 0 or dec['H'] > 960 or
                  dec['W'] == 0 or dec['W'] > 960 or dec['G'] > 11 or dec['tile'] == 0 or
                  dec['tile'] > 480)
            if v1 and v2:
                raise Ambiguous("0x01 and 0x02 violations at once")
            if v1:
                out = self._fault(js, 0x01, node, False, done, unknown, trace, key, commit)
                out.done_before = before
                return out
            if v2:
                out = self._fault(js, 0x02, node, False, done, unknown, trace, key, commit)
                out.done_before = before
                return out
            for dep in (dec['dep_a'], dec['dep_b']):
                if dep == 0xFF:
                    continue
                bad = False
                if dep >= N_NODES:
                    bad = True
                elif dep >= self.prog_count:
                    raise Ambiguous("dependency index in [PROG_COUNT, 84)")
                elif not done[dep]:
                    bad = True
                if bad:
                    out = self._fault(js, 0x05, node, False, done, unknown, trace, key, commit)
                    out.done_before = before
                    return out
            pidx = dec['pidx']
            if pidx >= N_NODES:
                raise Ambiguous("param_idx >= 84")
            w2 = param_w2(self.par[pidx])
            rows = (w2 >> 10) & 0x3FF
            layer = dec['layer']
            if rows > 0:
                if key[0] == 'INVALID':
                    rl = 1
                elif key[0] == 'KEY':
                    rl = 0 if key[1:] == (wrow, layer) else 1
                else:
                    rl = 2
                newkey = ('KEY', wrow, layer)
            else:
                rl = 2
                newkey = ('UNKNOWN',)
            k = len(trace)
            if inj is not None and inj[1] == k:
                ik = inj[0]
                if ik in ('wlerr', 'hang_wload'):
                    if rl != 1:
                        raise Ambiguous("reload injection on a node without a known reload")
                    out = self._fault(js, 0x09 if ik == 'wlerr' else 0x04, node, False, done,
                                      unknown, trace, key, commit)
                    out.done_before = before
                    return out
                if ik in ('hang_own', 'hang_q'):
                    out = self._fault(js, 0x04, node, False, done, unknown, trace, key, commit)
                    out.done_before = before
                    return out
            trace.append((node, rl))
            key = newkey
            if inj is not None and inj[1] == k:
                ik = inj[0]
                if ik == 'fault':
                    out = self._fault(js, inj[2] if inj[2] else 0x0B, node, True, done, unknown,
                                      trace, key, commit, soft_code=inj[2])
                    out.done_before = before
                    return out
                if ik in ('hang_node', 'hang_ret'):
                    out = self._fault(js, 0x04, node, True, done, unknown, trace, key, commit)
                    out.done_before = before
                    return out
            done[node] = 1                                # COMMIT
            if nxt == 0xFF:
                break
            node = nxt
        out = Outcome(KIND_DONE)
        out.trace = trace
        out.irq_val, out.irq_mask = 0x01, 0x43
        out.done_before = before
        out.done_after = sum(1 << i for i, b in enumerate(done) if b)
        out.done_known = self.known_int()
        if commit:
            self.done = done
            self.key = key
        return out


# ----------------------------------------------------------------------------
# Script writer
# ----------------------------------------------------------------------------
class Script(object):
    def __init__(self):
        self.recs = []
        self.trace = []

    def add(self, words, comment=''):
        w = list(words) + [0] * (RECW - len(words))
        assert len(w) == RECW
        self.recs.append((w, comment))

    def trace_add(self, tr):
        off = len(self.trace)
        for (n, rl) in tr:
            self.trace.append(((rl & 3) << 8) | (n & 0xFF))
        return off

    def write(self, prefix):
        with open(prefix + '.scr', 'w') as f:
            for w, c in self.recs:
                f.write(' '.join('%08x' % (x & 0xFFFFFFFF) for x in w))
                if c:
                    f.write(' // ' + c)
                f.write('\n')
            f.write(' '.join('%08x' % x for x in ([OP_END] + [0] * (RECW - 1))) + ' // end\n')
        with open(prefix + '.trc', 'w') as f:
            for t in self.trace:
                f.write('%08x\n' % t)
            f.write('00000000\n')
        with open(prefix + '.cnt', 'w') as f:                  # exact word counts for $readmemh
            f.write('%08x\n%08x\n' % ((len(self.recs) + 1) * RECW, len(self.trace) + 1))


# ----------------------------------------------------------------------------
# Table generation (synthetic descriptor / parameter tables)
# ----------------------------------------------------------------------------
def gen_table(rng, remap=True, same_layer=True, rows0=0.25):
    desc = [None] * N_NODES
    par = [None] * N_NODES
    pidx = list(range(N_NODES))
    if remap:
        sel = [n for n in range(N_NODES) if rng.random() < 0.3]
        shuf = list(sel)
        rng.shuffle(shuf)
        for a, b in zip(sel, shuf):
            pidx[a] = b
    pairs = set()
    if same_layer:
        for n in range(N_NODES - 1):
            if model_of(n) == model_of(n + 1) and rng.random() < 0.12 and n not in pairs:
                pairs.add(n + 1)
                pidx[n + 1] = pidx[n]
    for n in range(N_NODES):
        m = model_of(n)
        first = MODEL_FIRST[m]
        last = first + MODEL_LEN[m] - 1
        nxt = 0xFF if n == last else n + 1
        dep_a = 0xFF if n == first else n - 1
        dep_b = 0xFF
        if n - first >= 3 and rng.random() < 0.2:
            dep_b = rng.randrange(first, n - 1)
        layer = n - first
        if rng.random() < 0.25:
            layer = rng.randrange(256)                  # exercise the whole layer_id field
        if n in pairs:
            layer = desc[n - 1] and decode_desc(desc[n - 1])['layer']
        desc[n] = pack_desc(node_id=n, layer=layer, op=rng.randrange(7), profile=rng.randrange(8),
                            flags=rng.randrange(256), sa=rng.randrange(2), da=rng.randrange(2),
                            dep_a=dep_a, dep_b=dep_b, sb=rng.randrange(2), pidx=pidx[n],
                            C=rng.randrange(1, 129), H=rng.randrange(1, 961), W=rng.randrange(1, 961),
                            Kf=rng.randrange(64), G=rng.randrange(1, 12), tile=rng.randrange(1, 481),
                            nxt=nxt)
    for p in range(N_NODES):
        rows = 0 if rng.random() < rows0 else rng.randrange(1, 513)
        wrb = rng.randrange(1024)
        pb = rng.randrange(4096)
        par[p] = pack_param(rng.getrandbits(32), rng.getrandbits(32),
                            (pb << 20) | (rows << 10) | wrb, rng.getrandbits(32))
    # same-layer pairs must share the whole weight descriptor (param_idx already shared)
    return desc, par


# ----------------------------------------------------------------------------
# Suite builder
# ----------------------------------------------------------------------------
class Suite(object):
    def __init__(self, name, seed):
        self.name = name
        self.rng = random.Random(seed)
        self.sc = Script()
        self.sim = Sim()
        self.jc = 0
        self.stats = {}

    def stat(self, k):
        self.stats[k] = self.stats.get(k, 0) + 1

    # --- primitives -------------------------------------------------------
    def note(self, text):
        self.sc.add([OP_NOTE], text)

    def wr(self, addr, data, comment=''):
        self.sc.add([OP_WRREG, addr, data & 0xFFFFFFFF], comment or ('WRREG %03x' % addr))
        self.sim.apply_wr(addr, data)

    def patch(self, idx, is_param, data, via_apb=False):
        w = [OP_PATCH, (1 << 16 if via_apb else 0) | (1 << 8 if is_param else 0) | idx,
             data & 0xFFFFFFFF, (data >> 32) & 0xFFFFFFFF, (data >> 64) & 0xFFFFFFFF,
             (data >> 96) & 0xFFFFFFFF]
        self.sc.add(w, 'PATCH %s[%d]%s' % ('param' if is_param else 'desc', idx,
                                             ' apb' if via_apb else ''))
        if is_param:
            self.sim.par[idx] = data
        else:
            self.sim.desc[idx] = data

    def load_tables(self, desc, par, via_apb=False):
        for i in range(N_NODES):
            self.patch(i, False, desc[i], via_apb)
        for i in range(N_NODES):
            self.patch(i, True, par[i], via_apb)

    def env(self, rdy_mode=0, rdy_dly=0, nd_dly=4, ret_mode=0, ret_dly=2, ep_period=0, ep_count=0,
            own_mode=0, own_dly=1, q_mode=0, q_dly=2, wl_dly=1, inj_k=None, inj_dly=3, inj_code=0,
            wlerr_k=None, wlerr_dly=1, hang_kind=0, hang_k=None, comment='ENV'):
        # stimulus consistency: engine_progress pulses legitimately keep the watchdog alive, so a hung node must be silent
        assert not (hang_kind == 1 and ep_period > 0), 'hang_node with engine_progress: the watchdog would never fire'
        w = [OP_ENV, rdy_mode, rdy_dly, nd_dly, ret_mode, ret_dly, ep_period, ep_count, own_mode,
             own_dly, q_mode, q_dly, wl_dly, NONE32 if inj_k is None else inj_k, inj_dly, inj_code,
             NONE32 if wlerr_k is None else wlerr_k, wlerr_dly, hang_kind,
             NONE32 if hang_k is None else hang_k]
        self.sc.add(w, comment)

    def rand_env(self, hang=None, inject=None, fast=False):
        r = self.rng
        kw = dict(rdy_mode=r.randrange(2), rdy_dly=r.randrange(0, 30),
                  nd_dly=r.randrange(1, 60 if fast else 150),
                  ret_mode=r.randrange(2), ret_dly=r.randrange(1, 60 if fast else 150),
                  own_mode=0 if r.random() < 0.6 else 1, own_dly=r.randrange(0, 50),
                  q_mode=0 if r.random() < 0.6 else 1, q_dly=r.randrange(0, 180),
                  wl_dly=r.randrange(1, 40))
        if r.random() < 0.2:
            kw['ep_period'] = r.randrange(20, 90)
            kw['ep_count'] = 0
        if hang:
            kw['hang_kind'], kw['hang_k'] = hang
            if hang[0] == 1:                 # a node that never completes must not keep reporting engine_progress
                kw['ep_period'] = 0
                kw['ep_count'] = 0
        if inject:
            ik, k, code = inject
            if ik == 'fault':
                kw['inj_k'], kw['inj_code'], kw['inj_dly'] = k, code, r.randrange(1, 40)
            elif ik == 'wlerr':
                kw['wlerr_k'], kw['wlerr_dly'] = k, r.randrange(1, 20)
        return kw

    def w1c(self, v=0xFF):
        self.sc.add([OP_W1C, v], 'W1C IRQ_STATUS')

    def sreset(self, note=''):
        self.sc.add([OP_SRESET], 'SOFT_RESET ' + note)
        self.sim.soft_reset()
        self.sim.enable = 1

    def wait(self, n):
        self.sc.add([OP_WAIT, n], 'WAIT')

    def rdchk(self, addr, exp, mask, comment=''):
        self.sc.add([OP_RDCHK, addr, exp & 0xFFFFFFFF, mask & 0xFFFFFFFF], comment or 'RDCHK %03x' % addr)

    def rdchk_sb(self):
        d = self.sim.done_int()
        k = self.sim.known_int()
        self.rdchk(A_SB0, d & 0xFFFFFFFF, k & 0xFFFFFFFF, 'RDCHK SCOREBOARD0')
        self.rdchk(A_SB1, (d >> 32) & 0xFFFFFFFF, (k >> 32) & 0xFFFFFFFF, 'RDCHK SCOREBOARD1')
        m2 = (k >> 64) & 0xFFFFF
        e2 = (d >> 64) & 0xFFFFF
        if self.sim.fault is not None:
            m2 |= 1 << 29
            e2 |= 1 << 29
        else:
            m2 |= 0xFFF00000                           # busy_count, busy_any, fault_any, reserved = 0
        self.rdchk(A_SB2, e2, m2, 'RDCHK SCOREBOARD2')

    def next_id(self):
        self.jc += 1
        base = (self.jc << 8) | self.rng.randrange(256)
        if self.jc % 7 == 0:
            base |= 0x80000000
        return base

    def init(self, desc, par, via_apb=False, wdog=4096):
        self.wr(A_CTRL, 0x5, 'CTRL ENABLE|IRQ_EN')
        self.wr(A_IRQ_MASK, 0xFF)
        self.wr(A_WDOG, wdog)
        self.wr(A_PROG_COUNT, 84)
        self.load_tables(desc, par, via_apb)
        self.env(comment='ENV default')

    # --- jobs -------------------------------------------------------------
    def job(self, start, model=None, frame=None, inject=None, wrow=None, wparam=None, job_id=None,
            env=None, garbage=True, comment='', tmo_extra=0):
        r = self.rng
        model = r.randrange(4) if model is None else model
        frame = r.randrange(65536) if frame is None else frame
        jd = (frame << 16) | ((model & 3) << 8) | (start & 0xFF)
        if garbage and r.random() < 0.3:
            jd |= r.randrange(64) << 10               # reserved bits carry garbage
        wr = SPEC_WROW[model_of(start % N_NODES)] if wrow is None else wrow
        wp = SPEC_WPARAM[model_of(start % N_NODES)] if wparam is None else wparam
        wr_w = wr | ((r.getrandbits(20) << 12) if (garbage and r.random() < 0.3) else 0)
        wp_w = wp | ((r.getrandbits(12) << 20) if (garbage and r.random() < 0.3) else 0)
        jid = self.next_id() if job_id is None else job_id
        self.wr(A_JOB_DESC, jd)
        self.wr(A_WROW, wr_w)
        self.wr(A_WPARAM, wp_w)
        js = JobSpec(jid, jd, wr_w, wp_w, inject)
        out = self.sim.eval_job(js, commit=True)
        # environment
        if env is not None:
            self.env(comment='ENV job', **env)
        self.w1c(0xFF)
        self.emit_submit(js, out, comment)
        self.stat('job_%s' % ('done', 'fault', 'nostart')[out.kind])
        return out

    def emit_submit(self, js, out, comment=''):
        w = [0] * RECW
        w[0] = OP_SUBMIT
        w[1] = js.job_id
        w[2] = out.kind
        w[3] = out.fi
        w[4] = out.fi_mask
        w[5] = out.soft_val
        w[6] = out.soft_mask
        w[7] = self.sc.trace_add(out.trace)
        w[8] = len(out.trace)
        if out.kind == KIND_FAULT and out.cur is not None:
            w[9] = (1 << 8) | out.cur
        w[10] = (out.irq_val & 0xFF) | ((out.irq_mask & 0xFF) << 8)
        flags = 0
        if out.start_rejected:
            flags |= 1
        if out.kind == KIND_DONE:
            flags |= 2
        w[11] = flags
        w[12] = out.done_after & 0xFFFFFFFF
        w[13] = (out.done_after >> 32) & 0xFFFFFFFF
        w[14] = (out.done_after >> 64) & 0xFFFFF
        w[15] = out.done_known & 0xFFFFFFFF
        w[16] = (out.done_known >> 32) & 0xFFFFFFFF
        w[17] = (out.done_known >> 64) & 0xFFFFF
        w[18] = out.done_before & 0xFFFFFFFF
        w[19] = (out.done_before >> 32) & 0xFFFFFFFF
        w[20] = (out.done_before >> 64) & 0xFFFFF
        hang = js.inject is not None and js.inject[0].startswith('hang')
        w[21] = 4000 + 520 * (len(out.trace) + 2) + (self.sim.watchdog * 3 if hang else 0) + \
            (self.sim.watchdog * 2 if out.cause == 0x04 else 0)
        self.sc.add(w, ('SUBMIT %s %s start=%d trace=%d%s' % (
            ('DONE', 'FAULT', 'NOSTART')[out.kind],
            ('cause=%02x' % out.cause) if out.kind == KIND_FAULT else '',
            js.jobdesc & 0xFF, len(out.trace), (' ' + comment) if comment else '')).replace('  ', ' '))

    def abort(self, start, delay, gap, model=None, env=None):
        r = self.rng
        model = r.randrange(4) if model is None else model
        jd = (r.randrange(65536) << 16) | ((model & 3) << 8) | (start & 0xFF)
        self.wr(A_JOB_DESC, jd)
        self.wr(A_WROW, SPEC_WROW[model_of(start)])
        self.wr(A_WPARAM, SPEC_WPARAM[model_of(start)])
        if env is not None:
            self.env(comment='ENV abort job', **env)
        self.w1c(0xFF)
        jid = self.next_id()
        self.sc.add([OP_ABORT, jid, delay, gap], 'ABORT job %d after %d cycles gap %d' % (start, delay, gap))
        self.sim.soft_reset()
        self.sim.enable = 1
        self.stat('abort')


# ----------------------------------------------------------------------------
# Chain helpers
# ----------------------------------------------------------------------------
def follow(desc, start, limit=100):
    n = start
    chain = []
    while n != 0xFF and len(chain) < limit and n < N_NODES:
        chain.append(n)
        n = decode_desc(desc[n])['nxt']
    return chain


# ----------------------------------------------------------------------------
# Suites
# ----------------------------------------------------------------------------
def suite_entry(seed):
    """Synthetic descriptor table, the four entry points and the D.11 done-bit rules."""
    S = Suite('entry', seed)
    r = S.rng
    desc, par = gen_table(r)
    S.init(desc, par)
    S.note('--- four entry points START_NODE 0/47/60/72 in model order')
    for m in range(4):
        S.job(MODEL_FIRST[m], model=m, comment='entry model %d' % m)
        S.rdchk_sb()
    S.note('--- again in reverse order, random environment (cleared on start, set at commit, others untouched)')
    for m in (3, 2, 1, 0):
        S.job(MODEL_FIRST[m], model=m, env=S.rand_env(fast=True), comment='rerun model %d' % m)
    S.rdchk_sb()
    S.note('--- same chain twice in a row')
    S.job(60, model=2, env=S.rand_env(fast=True))
    S.job(60, model=2, env=S.rand_env(fast=True))
    S.note('--- MODEL field does not select the chain, START_NODE does')
    S.job(47, model=3, frame=0xFFFF, env=S.rand_env(fast=True))
    S.job(72, model=0, frame=0, env=S.rand_env(fast=True))
    S.note('--- mid-chain entry (dependencies done by the earlier runs) and one-node chains')
    S.job(10, model=0, env=S.rand_env(fast=True), comment='mid-chain 10')
    S.job(40, model=0, env=S.rand_env(fast=True), comment='mid-chain 40')
    for last in (46, 59, 71, 83):
        S.job(last, model=model_of(last), env=S.rand_env(fast=True), comment='last node %d' % last)
    S.rdchk_sb()
    S.note('--- after SOFT_RESET: mid-chain entry has unmet dependencies -> FAULT 0x05')
    S.sreset()
    S.rdchk_sb()
    S.job(10, model=0, comment='dep not done')
    S.sreset()
    S.job(49, model=1, comment='dep not done (helmet)')
    S.sreset()
    S.note('--- chain start then single re-entry: helmet, then a mid entry whose dependency is done')
    S.job(47, model=1, env=S.rand_env(fast=True))
    S.job(55, model=1, env=S.rand_env(fast=True), comment='mid entry, dep done')
    S.sreset()
    S.note('--- one chain through all 84 nodes (boundary of the chain-length limit)')
    d_orig = {n: S.sim.desc[n] for n in (46, 59, 71)}
    for n in (46, 59, 71):
        dd = decode_desc(S.sim.desc[n])
        S.patch(n, False, refix((S.sim.desc[n] & ~(0xFF << 8)) | ((n + 1) << 8)))
    S.job(0, model=0, env=S.rand_env(fast=True), comment='84-node chain', tmo_extra=0)
    S.rdchk_sb()
    S.sreset()
    S.note('--- 84-node chain once more with PROG_COUNT = 84 explicitly rewritten, then restore links')
    S.wr(A_PROG_COUNT, 84)
    S.job(0, model=0, env=S.rand_env(fast=True), comment='84-node chain again')
    S.sreset()
    for n in (46, 59, 71):
        S.patch(n, False, d_orig[n])
    S.note('--- PROG_COUNT = 10: chain limited by next_node and START_NODE checks')
    S.wr(A_PROG_COUNT, 10)
    S.job(10, model=0, comment='START_NODE == PROG_COUNT')
    S.sreset()
    S.job(0, model=0, comment='next_node 10 >= PROG_COUNT at node 9 -> FAULT 0x01 after 9 nodes')
    S.sreset()
    n9 = S.sim.desc[9]
    S.patch(9, False, refix((n9 & ~(0xFF << 8)) | (0xFF << 8)))
    S.job(0, model=0, env=S.rand_env(fast=True), comment='chain 0..9 with PROG_COUNT 10')
    S.job(9, model=0, comment='single node 9')
    S.patch(9, False, n9)
    S.wr(A_PROG_COUNT, 0)                                   # clamps to 1
    S.job(1, model=0, comment='PROG_COUNT clamped to 1: START_NODE 1')
    S.sreset()
    S.wr(A_PROG_COUNT, 200)                                 # clamps to 84
    S.job(83, model=3, comment='PROG_COUNT clamped to 84: START_NODE 83 dependency not done')
    S.sreset()
    S.wr(A_PROG_COUNT, 84)
    S.note('--- dropped submits')
    S.wr(A_CTRL, 0x4, 'CTRL ENABLE=0')
    S.job(0, model=0, comment='ENABLE=0 -> silently dropped')
    S.wr(A_CTRL, 0x5, 'CTRL ENABLE|IRQ_EN')
    S.job(0, model=0, job_id=0, comment='job code 0 is not a submit')
    S.job(0, model=0, env=S.rand_env(fast=True), comment='accepted after the dropped ones')
    S.rdchk_sb()
    S.sreset()
    S.note('--- 32-bit job codes')
    S.job(72, model=3, job_id=0x80000000, env=S.rand_env(fast=True))
    S.job(72, model=3, job_id=0xFFFFFFFF, env=S.rand_env(fast=True))
    S.job(72, model=3, job_id=0x00000100, env=S.rand_env(fast=True))
    S.sreset()
    S.sc.add([OP_END])
    return S


def corrupt_choices(rng, dec_node, prog_count):
    pass


def suite_fault(seed):
    """Every FAULT_INFO cause with source/type/slot, IRQ and recovery."""
    S = Suite('fault', seed)
    r = S.rng
    desc, par = gen_table(r, remap=False, same_layer=False, rows0=0.0)
    S.init(desc, par, wdog=4096)

    def restore(n):
        S.patch(n, False, desc[n])

    def good():
        S.job(MODEL_FIRST[1], model=1, env=S.rand_env(fast=True), comment='sanity after recovery')

    def chk_fault(start, n_patch, newd, comment, model=None, env=None):
        S.patch(n_patch, False, newd)
        o = S.job(start, model=model if model is not None else model_of(start), env=env,
                  comment=comment)
        S.sreset()
        restore(n_patch)
        return o

    def setf(d, **kw):
        dd = decode_desc(d)
        dd.update(kw)
        return pack_desc(node_id=dd['node_id'], layer=dd['layer'], op=dd['op'], profile=dd['profile'],
                         flags=dd['flags'], sa=dd['sa'], da=dd['da'], dep_a=dd['dep_a'],
                         dep_b=dd['dep_b'], sb=dd['sb'], pidx=dd['pidx'], C=dd['C'], H=dd['H'],
                         W=dd['W'], Kf=dd['Kf'], G=dd['G'], tile=dd['tile'], nxt=dd['nxt'])

    S.note('--- 0x03 CRC: single bit flips in every field, and in the checksum itself')
    for bit in (127, 120, 119, 112, 111, 100, 96, 95, 94, 93, 86, 85, 78, 77, 76, 69, 64, 63, 56, 55, 46,
                45, 36, 35, 30, 29, 26, 25, 16, 15, 8, 7, 3, 0):
        n = 47 + r.randrange(0, 13)
        bad = desc[n] ^ (1 << bit)
        chk_fault(47, n, bad, 'CRC bit %d at node %d' % (bit, n), env=S.rand_env(fast=True))
    good()
    S.sreset()

    S.note('--- 0x01 descriptor: op, profile, next_node')
    for op in (7, 8, 15):
        n = 47 + r.randrange(0, 13)
        chk_fault(47, n, setf(desc[n], op=op), 'op=%d at node %d' % (op, n), env=S.rand_env(fast=True))
    for pr in (8, 12, 15):
        n = 60 + r.randrange(0, 12)
        chk_fault(60, n, setf(desc[n], profile=pr), 'profile=%d at node %d' % (pr, n),
                  env=S.rand_env(fast=True))
    for nxt in (84, 85, 128, 254):
        n = 72 + r.randrange(0, 11)
        chk_fault(72, n, setf(desc[n], nxt=nxt), 'next_node=%d at node %d' % (nxt, n),
                  env=S.rand_env(fast=True))
    n = 50
    chk_fault(47, n, setf(desc[n], nxt=n), 'next_node == self (%d)' % n, env=S.rand_env(fast=True))
    n = 83
    chk_fault(72, n, setf(desc[n], nxt=n), 'next_node == self on the last node', env=S.rand_env(fast=True))
    n = 59
    chk_fault(47, n, setf(desc[n], nxt=0), 'next_node 0 on the last node (valid index, chain continues)')

    S.note('--- 0x02 shape / limit, including C > 128')
    shape = [('C', 0), ('C', 129), ('C', 200), ('C', 255), ('H', 0), ('H', 961), ('H', 1023),
             ('W', 0), ('W', 961), ('W', 1023), ('G', 12), ('G', 15), ('tile', 0), ('tile', 481),
             ('tile', 1023)]
    for (fld, val) in shape:
        n = 47 + r.randrange(0, 13)
        chk_fault(47, n, setf(desc[n], **{fld: val}), '%s=%d at node %d' % (fld, val, n),
                  env=S.rand_env(fast=True))
    n = 47
    S.note('--- boundaries that must NOT fault')
    for (fld, val) in (('C', 128), ('C', 1), ('H', 960), ('W', 960), ('G', 11), ('tile', 480)):
        n = 47 + r.randrange(0, 13)
        S.patch(n, False, setf(desc[n], **{fld: val}))
        S.job(47, model=1, env=S.rand_env(fast=True), comment='limit %s=%d accepted' % (fld, val))
        restore(n)
    S.sreset()

    S.note('--- 0x05 dependency')
    for (which, dep) in (('dep_a', 70), ('dep_b', 70), ('dep_a', 84), ('dep_b', 84), ('dep_a', 200),
                         ('dep_b', 254), ('dep_a', 59), ('dep_b', 72)):
        n = 49 + r.randrange(0, 8)
        o = chk_fault(47, n, setf(desc[n], **{which: dep}), '%s=%d at node %d' % (which, dep, n),
                      env=S.rand_env(fast=True))
    for n in (49, 55):
        chk_fault(47, n, setf(desc[n], dep_b=n), 'self dependency at node %d' % n)
    # dependency on a node of the same chain that is a later one (not yet done)
    chk_fault(47, 49, setf(desc[49], dep_b=57), 'forward dependency 49 -> 57')
    S.note('--- priority CRC > DECODE > DEP (Spec lifecycle order)')
    n = 52
    bad = setf(desc[n], op=9, dep_b=79) ^ (1 << 100)
    chk_fault(47, n, bad, 'CRC + op + dep -> 0x03')
    chk_fault(47, n, setf(desc[n], op=9, dep_b=79), 'op + dep -> 0x01')
    chk_fault(47, n, setf(desc[n], C=0, dep_b=79), 'C + dep -> 0x02')
    S.note('--- START_NODE out of range')
    for sn in (84, 85, 100, 128, 255):
        S.job(sn, model=r.randrange(4), comment='START_NODE %d' % sn)
        S.sreset()
    S.wr(A_PROG_COUNT, 60)
    for sn in (60, 61, 83):
        S.job(sn, model=r.randrange(4), comment='START_NODE %d with PROG_COUNT 60' % sn)
        S.sreset()
    S.job(59, model=1, comment='START_NODE 59 < PROG_COUNT 60: dependency not done')
    S.sreset()
    S.wr(A_PROG_COUNT, 84)

    S.note('--- 0x07..0x0B reported by the engine through node_fault / ext_fault_code')
    for code in (0x07, 0x08, 0x09, 0x0A, 0x0B):
        for k in (0, 2):
            S.job(47, model=1, inject=('fault', k, code),
                  env=S.rand_env(inject=('fault', k, code), fast=True),
                  comment='node_fault code %02x at dispatch %d' % (code, k))
            S.sreset()
    S.job(47, model=1, inject=('fault', 1, 0), env=S.rand_env(inject=('fault', 1, 0), fast=True),
          comment='node_fault with code 0')
    S.sreset()
    S.note('--- weight loader error')
    S.job(47, model=1, inject=('wlerr', 0, 0), env=S.rand_env(inject=('wlerr', 0, 0), fast=True),
          comment='wload_error at the first reload')
    S.sreset()
    S.job(47, model=1, inject=('wlerr', 3, 0), env=S.rand_env(inject=('wlerr', 3, 0), fast=True),
          comment='wload_error at dispatch 3')
    S.sreset()

    S.note('--- 0x04 watchdog: engine never answers (node_done / output_retired / reload / owner / quiescence)')
    S.wr(A_WDOG, 300)
    for (hk, kind, k) in ((1, 'hang_node', 0), (1, 'hang_node', 2), (2, 'hang_ret', 1), (3, 'hang_wload', 2),
                          (4, 'hang_own', 0), (4, 'hang_own', 3), (5, 'hang_q', 1)):
        env = S.rand_env(fast=True, hang=(hk, k))
        env['nd_dly'] = max(1, min(env['nd_dly'], 60))
        env['q_mode'] = 0 if hk != 5 else env['q_mode']
        S.job(47, model=1, inject=(kind, k, 0), env=env, comment='%s at dispatch %d' % (kind, k))
        S.sreset()
    S.wr(A_WDOG, 4096)
    good()
    S.sreset()

    S.note('--- submit while a fault is latched is ignored; fault stays until SOFT_RESET')
    n = 49
    S.patch(n, False, setf(desc[n], dep_b=79))
    S.job(47, model=1, comment='latch a fault')
    S.job(47, model=1, comment='submit while FAULT latched -> ignored')
    S.job(60, model=2, comment='another submit while FAULT latched -> ignored')
    S.rdchk_sb()
    S.sreset()
    restore(n)
    good()
    S.sc.add([OP_END])
    return S


def suite_random(seed, njobs):
    """Fixed-seed random job mix with fault patches, injections, aborts and register noise."""
    S = Suite('random', seed)
    r = S.rng
    desc, par = gen_table(r)
    S.init(desc, par)

    def setf(d, **kw):
        dd = decode_desc(d)
        dd.update(kw)
        return pack_desc(node_id=dd['node_id'], layer=dd['layer'], op=dd['op'], profile=dd['profile'],
                         flags=dd['flags'], sa=dd['sa'], da=dd['da'], dep_a=dd['dep_a'],
                         dep_b=dd['dep_b'], sb=dd['sb'], pidx=dd['pidx'], C=dd['C'], H=dd['H'],
                         W=dd['W'], Kf=dd['Kf'], G=dd['G'], tile=dd['tile'], nxt=dd['nxt'])

    def pick_start():
        x = r.random()
        if x < 0.55:
            return MODEL_FIRST[r.randrange(4)]
        if x < 0.92:
            return r.randrange(N_NODES)
        return r.randrange(N_NODES, 256)

    def short_chain(start):
        return follow(S.sim.desc, start, 14) if start < N_NODES else []

    def corrupt(d, n, ch, k):
        cls = r.randrange(8)
        if cls == 0:
            return d ^ (1 << r.randrange(128))
        if cls == 1:
            return setf(d, op=r.randrange(7, 16))
        if cls == 2:
            return setf(d, profile=r.randrange(8, 16))
        if cls == 3:
            return setf(d, nxt=r.choice([n, r.randrange(S.sim.prog_count, 255)]))
        if cls == 4:
            fld = r.choice(['C', 'H', 'W', 'G', 'tile'])
            val = {'C': r.choice([0, 129, 255]), 'H': r.choice([0, 961, 1023]),
                   'W': r.choice([0, 961, 1023]), 'G': r.choice([12, 15]),
                   'tile': r.choice([0, 481, 1023])}[fld]
            return setf(d, **{fld: val})
        if cls == 5:
            return setf(d, dep_b=r.choice([84, 150, 254, n]))
        if cls == 6:
            later = [m for m in range(N_NODES) if m not in ch[:k + 1]]
            return setf(d, dep_a=r.choice(later))
        return refix(d ^ (1 << (8 + r.randrange(120)))) ^ (1 << 3)

    done_jobs = 0
    guard = 0
    while done_jobs < njobs and guard < njobs * 20:
        guard += 1
        x = r.random()
        try:
            if x < 0.42:                                                   # plain job
                s0 = pick_start()
                S.job(s0, env=S.rand_env(fast=(len(short_chain(s0)) > 6)))
                done_jobs += 1
            elif x < 0.64:                                                 # patched descriptor fault
                s0 = MODEL_FIRST[r.randrange(4)] if r.random() < 0.7 else r.randrange(N_NODES)
                ch = short_chain(s0)
                if not ch:
                    continue
                k = r.randrange(len(ch))
                n = ch[k]
                orig = S.sim.desc[n]
                nd = corrupt(orig, n, ch, k)
                S.patch(n, False, nd, via_apb=(r.random() < 0.15))
                try:
                    S.job(s0, env=S.rand_env(fast=True), comment='patched node %d' % n)
                    S.sreset()
                    done_jobs += 1
                finally:
                    S.patch(n, False, orig)
            elif x < 0.76:                                                 # injections
                s0 = MODEL_FIRST[r.randrange(4)]
                dry = S.sim.eval_job(JobSpec(1, s0, SPEC_WROW[model_of(s0)], 0), commit=False)
                if len(dry.trace) < 3 or dry.kind != KIND_DONE:
                    continue
                k = r.randrange(len(dry.trace))
                ik = r.choice(['fault', 'fault', 'wlerr', 'hang_node', 'hang_ret', 'hang_wload',
                               'hang_own', 'hang_q'])
                code = r.choice([0x07, 0x08, 0x09, 0x0A, 0x0B]) if ik == 'fault' else 0
                if ik in ('wlerr', 'hang_wload') and dry.trace[k][1] != 1:
                    continue
                hang = {'hang_node': (1, k), 'hang_ret': (2, k), 'hang_wload': (3, k),
                        'hang_own': (4, k), 'hang_q': (5, k)}.get(ik)
                env = S.rand_env(fast=True, hang=hang, inject=(ik, k, code))
                if hang:
                    env['nd_dly'] = max(1, min(env['nd_dly'], 60))
                    if hang[0] == 5:
                        env['q_mode'] = 0
                    if hang[0] == 4:
                        env['own_mode'] = 0
                    S.wr(A_WDOG, 300)
                try:
                    S.job(s0, inject=(ik, k, code), env=env, comment='inject %s k=%d' % (ik, k))
                    S.sreset()
                    done_jobs += 1
                finally:
                    if hang:
                        S.wr(A_WDOG, 4096)
            elif x < 0.84:                                                 # abort by SOFT_RESET
                s0 = pick_start() % N_NODES
                S.abort(s0, r.choice([1, 2, 3, 5, 9, r.randrange(10, 400), r.randrange(100, 160),
                                      r.randrange(120, 700)]),
                        r.choice([2, 3, 5, 8, 12, 20]), env=S.rand_env(fast=True))
                done_jobs += 1
                if r.random() < 0.5:
                    s2 = MODEL_FIRST[r.randrange(4)]
                    S.job(s2, env=S.rand_env(fast=True), comment='job after abort')
                    done_jobs += 1
            elif x < 0.90:                                                 # dropped / ignored submits
                if r.random() < 0.5:
                    S.wr(A_CTRL, 0x4)
                    S.job(pick_start() % N_NODES, comment='dropped (ENABLE=0)')
                    S.wr(A_CTRL, 0x5)
                else:
                    S.job(pick_start() % N_NODES, job_id=0, comment='job code 0')
                done_jobs += 1
            elif x < 0.95:                                                 # PROG_COUNT games
                v = r.randrange(1, 90)
                S.wr(A_PROG_COUNT, v)
                try:
                    S.job(pick_start(), env=S.rand_env(fast=True), comment='PROG_COUNT=%d' % v)
                    S.sreset()
                    done_jobs += 1
                finally:
                    S.wr(A_PROG_COUNT, 84)
            else:                                                          # register noise
                S.rdchk_sb()
                S.wr(A_WROW, r.getrandbits(32))
                S.wr(A_WPARAM, r.getrandbits(32))
                S.rdchk(A_WROW, S.sim.regs['wrow'], 0xFFFFFFFF, 'WROW_BASE readback')
                S.rdchk(A_WPARAM, S.sim.regs['wparam'], 0xFFFFFFFF, 'WPARAM_BASE readback')
                done_jobs += 1
        except Ambiguous:
            S.stat('ambiguous_skipped')
            continue
        if S.sim.fault is not None:       # a FAULT stays latched until SOFT_RESET: clear it for the next case
            S.sreset()
    S.sc.add([OP_END])
    return S


def suite_bundle(hexdir, seed):
    """The real 84-node bundle (gen_p10_program.py --hex-dir output) loaded through the APB HOST window."""
    S = Suite('bundle', seed)
    r = S.rng
    desc = [int(l.strip(), 16) for l in open(os.path.join(hexdir, 'desc.hex')) if l.strip()]
    par = [int(l.strip(), 16) for l in open(os.path.join(hexdir, 'param.hex')) if l.strip()]
    assert len(desc) == N_NODES and len(par) == N_NODES
    S.wr(A_CTRL, 0x5, 'CTRL ENABLE|IRQ_EN')
    S.wr(A_IRQ_MASK, 0xFF)
    S.wr(A_WDOG, 4096)
    S.wr(A_PROG_COUNT, 84)
    S.load_tables(desc, par, via_apb=True)
    S.rdchk(A_HOST_STAT, 168 << 10, 0x3FC00 | 0x300, 'HOST_STAT written_count=168, no error, idle')
    S.env(comment='ENV default')
    for m in range(4):
        S.job(MODEL_FIRST[m], model=m, frame=0x1000 + m, env=S.rand_env(fast=True),
              comment='bundle model %d' % m)
        S.rdchk_sb()
    S.note('--- second pass, reverse order, other environment')
    for m in (3, 2, 1, 0):
        S.job(MODEL_FIRST[m], model=m, frame=0x2000 + m, env=S.rand_env(fast=True),
              comment='bundle model %d (2nd)' % m)
    S.rdchk_sb()
    S.sreset()
    S.rdchk_sb()
    S.note('--- one coarse job and N ROI jobs per frame (Spec D.11): plate x3, helmet x2, OCR x2 back to back')
    S.job(0, model=0, frame=1, env=S.rand_env(fast=True))
    for m in (2, 2, 2, 1, 1, 3, 3):
        S.job(MODEL_FIRST[m], model=m, frame=0x3000 + m, env=S.rand_env(fast=True), comment='ROI model %d' % m)
    S.rdchk_sb()
    S.sreset()
    S.note('--- chain starts that are not model entries, on the real descriptors')
    S.job(0, model=0, frame=3, env=S.rand_env(fast=True))
    S.job(20, model=0, frame=3, env=S.rand_env(fast=True), comment='mid-chain 20 (dependencies done)')
    S.job(83, model=3, frame=3, comment='node 83: dependency 82 not done -> FAULT 0x05')
    S.sreset()
    S.sc.add([OP_END])
    return S


# ----------------------------------------------------------------------------
# Self test
# ----------------------------------------------------------------------------
def selftest(bundle_hex_dir=None):
    errs = 0

    def check(c, msg):
        nonlocal errs
        if not c:
            errs += 1
            print('SELFTEST FAIL: ' + msg)

    # CRC reference vectors (hand derived with the Spec D.1 rule: poly 0x07, init 0xFF, MSB first)
    # CRC property: a message followed by its own CRC byte has residue 0 for a non-reflected CRC with
    # init 0 only; with init 0xFF we check against an independent bytewise table implementation instead.
    tbl = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = ((c << 1) ^ 0x07) & 0xFF if c & 0x80 else (c << 1) & 0xFF
        tbl.append(c)

    def crc8_bytes(data, init=0xFF):
        c = init
        for b in data:
            c = tbl[c ^ b]
        return c
    rng = random.Random(12345)
    for _ in range(200):
        v = rng.getrandbits(120)
        bs = [(v >> (8 * i)) & 0xFF for i in range(14, -1, -1)]          # byte 15 .. byte 1, MSB first
        check(crc8(v) == crc8_bytes(bs), 'bitwise vs bytewise CRC-8')
    d = pack_desc(node_id=5, layer=3, op=1, profile=4, flags=0xA5, dep_a=2, dep_b=0xFF, pidx=7, C=24,
                  H=12, W=20, Kf=63, G=2, tile=3, nxt=0xFF)
    dd = decode_desc(d)
    check(dd['node_id'] == 5 and dd['layer'] == 3 and dd['op'] == 1 and dd['profile'] == 4 and
          dd['flags'] == 0xA5 and dd['dep_a'] == 2 and dd['dep_b'] == 0xFF and dd['pidx'] == 7 and
          dd['C'] == 24 and dd['H'] == 12 and dd['W'] == 20 and dd['Kf'] == 63 and dd['G'] == 2 and
          dd['tile'] == 3 and dd['nxt'] == 0xFF, 'descriptor pack/decode round trip')
    check(crc8(d >> 8) == dd['crc'], 'packed descriptor carries its CRC')
    # the real bundle: every descriptor CRC (computed by the generator with its own code) must match
    if bundle_hex_dir:
        desc = [int(l.strip(), 16) for l in open(os.path.join(bundle_hex_dir, 'desc.hex')) if l.strip()]
        par = [int(l.strip(), 16) for l in open(os.path.join(bundle_hex_dir, 'param.hex')) if l.strip()]
        check(len(desc) == 84 and len(par) == 84, 'bundle has 84 descriptors and 84 parameter rows')
        bad = [n for n in range(84) if crc8(desc[n] >> 8) != (desc[n] & 0xFF)]
        check(not bad, 'bundle descriptor CRC (independent implementation) nodes %s' % bad)
        for m in range(4):
            ch = follow(desc, MODEL_FIRST[m])
            check(ch == list(range(MODEL_FIRST[m], MODEL_FIRST[m] + MODEL_LEN[m])),
                  'bundle chain of model %d' % m)
        s = Sim()
        s.desc = desc
        s.par = par
        s.enable = 1
        for m in range(4):
            o = s.eval_job(JobSpec(1, MODEL_FIRST[m], SPEC_WROW[m], SPEC_WPARAM[m]))
            check(o.kind == KIND_DONE and len(o.trace) == MODEL_LEN[m], 'bundle model %d runs to DONE' % m)
        check(s.done_int() == (1 << 84) - 1, 'bundle: all 84 done bits set after the four jobs')
        # weight addressing of the real bundle against the Spec D.10 model table (first row / rows of each model)
        rows_of = (1018, 180, 149, 693)
        for n in range(84):
            m = model_of(n)
            w2 = param_w2(par[n])
            wrb, rows = w2 & 0x3FF, (w2 >> 10) & 0x3FF
            check(wrb + rows <= rows_of[m], 'node %d weight rows [%d,%d) inside model %d (%d rows)' % (n, wrb, wrb + rows, m, rows_of[m]))
        mp = os.path.join(os.path.dirname(os.path.abspath(bundle_hex_dir)), 'map.json')
        if os.path.exists(mp):
            import json
            j = json.load(open(mp))
            for m, e in enumerate(j['models']):
                check(e['start_node'] == MODEL_FIRST[m] and e['wrow_base'] == SPEC_WROW[m] and
                      e['wparam_base'] == SPEC_WPARAM[m],
                      'generator model table %d agrees with Spec D.3 / D.10 (START_NODE, WROW_BASE, WPARAM_BASE)' % m)
    # model sanity
    s = Sim()
    desc, par = gen_table(random.Random(1))
    s.desc, s.par = desc, par
    s.enable = 1
    o = s.eval_job(JobSpec(1, 0, 0, 0))
    check(o.kind == KIND_DONE and len(o.trace) == 47, 'synthetic chain 0..46')
    o = s.eval_job(JobSpec(2, 84, 0, 0))
    check(o.kind == KIND_FAULT and o.cause == 1 and o.start_rejected, 'START_NODE 84 -> 0x01')
    s.soft_reset()
    o = s.eval_job(JobSpec(3, 10, 0, 0))
    check(o.kind == KIND_FAULT and o.cause == 5 and o.fi == build_fi(5, 2, 2, 1), 'unmet dependency -> 0x05 slot 2')
    s.soft_reset()
    s.enable = 1
    bad = s.desc[3]
    s.desc[3] = bad ^ (1 << 90)
    o = s.eval_job(JobSpec(4, 0, 0, 0))
    check(o.kind == KIND_FAULT and o.cause == 3 and len(o.trace) == 3, 'CRC fault at node 3 after 3 dispatches')
    print('p10_job_ref selftest: %s (%d error(s))' % ('PASS' if errs == 0 else 'FAIL', errs))
    return 0 if errs == 0 else 1


def gen(outdir, seed, njobs, bundle_hex_dir):
    os.makedirs(outdir, exist_ok=True)
    suites = [('entry', suite_entry(seed)), ('fault', suite_fault(seed + 1)),
              ('random', suite_random(seed + 2, njobs))]
    if bundle_hex_dir:
        suites.append(('bundle', suite_bundle(bundle_hex_dir, seed + 3)))
    for name, S in suites:
        S.sc.write(os.path.join(outdir, name))
        print('p10_job_ref: suite %-6s records=%5d trace=%5d  %s' % (
            name, len(S.sc.recs), len(S.sc.trace),
            ' '.join('%s=%d' % kv for kv in sorted(S.stats.items()))))
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sub = ap.add_subparsers(dest='cmd')
    g = sub.add_parser('gen')
    g.add_argument('--out', required=True)
    g.add_argument('--seed', type=int, default=1)
    g.add_argument('--random-jobs', type=int, default=220)
    g.add_argument('--bundle-hex-dir')
    s = sub.add_parser('selftest')
    s.add_argument('--bundle-hex-dir')
    a = ap.parse_args()
    if a.cmd == 'gen':
        return gen(a.out, a.seed, a.random_jobs, a.bundle_hex_dir)
    if a.cmd == 'selftest':
        return selftest(a.bundle_hex_dir)
    ap.print_usage()
    return 2


if __name__ == '__main__':
    sys.exit(main())
