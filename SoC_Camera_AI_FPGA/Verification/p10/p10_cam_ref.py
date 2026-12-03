#!/usr/bin/env python3
"""p10_cam_ref.py - independent reference for the P10 camera path (Verification Plan VM-11, VM-12).

Covers eits_p10_cam_ring_writer and eits_p10_cam_cdc_bridge.  It is written from the documents only (Spec v2.4
sections 3.5/7.4/ICD D.7 and the Verification Plan rows VM-11/VM-12, INTERFACE.md 4.19/4.22, INTEGRATION_ADDENDUM 17.1),
never from the RTL bodies (these were opened only after the first complete testbench runs, to localise failures; the RTL
author's testbenches were never read).  Standard library only, writes nothing outside the directory given with --out.

What it provides to the testbenches (tb_p10_cam_ring_writer.v, tb_p10_cam_cdc_bridge.v, tb_p10_camera_stream.v):
  beats_<geom>.hex   one expected 256-bit beat per line (64 hex digits).  Pattern p occupies lines
                     p*BEATS .. p*BEATS+BEATS-1; pixel i of a frame is bits [16*(i%16)+15 : 16*(i%16)] of beat i//16
                     (ICD D.4 / Addendum 17.1: "16 pixel per beat, pixel i at bits [16i+15:16i]", row-major, 2560 B/row
                     for 1280 pixels).  The testbench source replays the pixels unpacked from this very file, so the
                     DUT packing is judged against the pack function below and nothing else.
  plan_<geom>.txt    the scenario script of the writer / bridge testbenches: one row of 16 integers per step; the ring
                     policy (slot allocation with wrap to the ring start, ACK release, overflow) is decided HERE and
                     the testbench only executes the script and compares (see RingModel).
  splan_<geom>.txt   the same for the integration testbench (camera -> bridge -> DDR write model -> firmware ACK).
  listing_*.txt      human readable listing of the scripts.

Ring policy (the only decision logic; Spec ICD D.7: "4 frames of 1,843,200 B fit the 8 MiB ring, 1,015,808 B are left over;
the fifth frame must come back to the start of the ring and must not straddle its end"):
  * a frame needs one whole free slot; slots are FRAME_BYTES long; nslots = RING_SIZE // FRAME_BYTES;
  * frame k that is accepted is placed at slot (accepted_count mod nslots) -> frame_base = ring_base + slot*FRAME_BYTES;
  * a VS that finds no free slot is DROPPED (overflow flag set and sticky until reset; no ring slot, no beat);
  * ACK releases whole frames in order (ack_len = FRAME_BYTES * n); free_bytes = RING_SIZE - outstanding*FRAME_BYTES.
    After the ring has wrapped an implementation may keep the unused tail of the ring accounted as used ("wrap gap" design,
    released by an ACK that covers it): the plan carries that value as the alternative (free_alt = free - tail), the testbench
    accepts either and learns which design it is facing; ACK fields of the script that release a frame at slot 0 of a later
    lap are marked negative -(nbytes + (k << 24)) so that the testbench can add the gap (k * tail) when the design counts it.

Usage:
  p10_cam_ref.py selftest
  p10_cam_ref.py info
  p10_cam_ref.py gen --out DIR [--geom ga,gb,...] [--kind writer|bridge|stream|all]
Exit status 0 only when the self test / generation succeeded.
"""
import argparse
import os
import sys

BEAT_PIX = 16
BEAT_BYTES = 32

# timing profile ids (the cycle level definitions live in the testbenches; documented here for the listings)
PROF = {
    'SLOW3': 0,    # one pixel every 3 clocks, short blanking (cooperative source: the as-built C1 loss cannot occur)
    'FAST': 1,     # one pixel per clock, de continuous inside every line (720p like), horizontal and vertical blanking
    'ZERO': 2,     # one pixel per clock, NO horizontal blanking: de stays high across line boundaries
    'DVP2': 3,     # one pixel every 2 clocks (eits_vid_cam_tap cam_pixel_valid like), single clock VS pulse
    'RAND': 4,     # random de gaps and random blanking, random VS width
    'TIGHT': 5,    # one pixel per clock, minimum vertical blanking, 1 clock VS
    'LONGVS': 6,   # one pixel per clock, VS held high for two line times
    'SLOW16': 7,   # one pixel every 16 clocks
}
PROF_NAME = {v: k for k, v in PROF.items()}

# scenario geometries (W multiple of 16).  'gfull' is the real 1280x720 / 8 MiB case.
GEOMS = {
    'ga': dict(W=32, H=28, RING=8192),        # frame 1792 B, ring 4.571 frames (tail 1024 B): scaled real ratio (real 4.551)
    'gb': dict(W=64, H=16, RING=8192),        # frame 2048 B, ring exactly 4 frames
    'gd': dict(W=32, H=8, RING=1024),         # frame 512 B, ring exactly 2 frames
    'gg': dict(W=48, H=30, RING=8192),        # frame 2880 B, 2 slots, tail 2432 B (> 0.8 frame)
    'gf': dict(W=32, H=8, RING=512),          # ring == one frame
    'ge': dict(W=256, H=64, RING=131072),     # frame 32 KiB = 1024 beats (> the 512 entry FIFO), 4 slots
    'gfull': dict(W=1280, H=720, RING=8 * 1024 * 1024),
    'gfulls': dict(W=1280, H=720, RING=8 * 1024 * 1024),   # same geometry, slow (SLOW3) camera: full-size ring wrap run
}


# ----------------------------------------------------------------------------------------------------------------
# pixel pattern and packing
# ----------------------------------------------------------------------------------------------------------------
def bij16(x):
    """invertible 16 bit mixer (xorshift, odd multiply, add): a bijection on 0..65535"""
    x &= 0xFFFF
    x ^= x >> 7
    x = (x * 0x9E37) & 0xFFFF
    x ^= x >> 9
    x = (x + 0x5A5B) & 0xFFFF
    x ^= (x << 3) & 0xFFFF
    x = (x * 0x2F6D) & 0xFFFF
    x ^= x >> 5
    return x


def pixel(pat, i):
    """pixel value of frame pattern `pat`, raster index i = y*W + x.  Inside one 65536-pixel window the value is a
    bijection of i (no repeats: any loss, duplication or reorder shifts the stream onto a different value); the
    upper index bits and the pattern id perturb the next window so that the stream is not periodic."""
    lo = i & 0xFFFF
    hi = i >> 16
    return bij16(lo ^ ((hi * 0x1B3D + pat * 0x4C95 + 0x0F0F) & 0xFFFF)) ^ ((pat * 0x0101) & 0xFFFF)


def frame_pixels(pat, w, h):
    return [pixel(pat, i) for i in range(w * h)]


def pack_beats(pixels):
    assert len(pixels) % BEAT_PIX == 0
    beats = []
    for b in range(0, len(pixels), BEAT_PIX):
        v = 0
        for k in range(BEAT_PIX):
            v |= (pixels[b + k] & 0xFFFF) << (16 * k)
        beats.append(v)
    return beats


def unpack_beats(beats):
    px = []
    for v in beats:
        for k in range(BEAT_PIX):
            px.append((v >> (16 * k)) & 0xFFFF)
    return px


# ----------------------------------------------------------------------------------------------------------------
# ring policy model
# ----------------------------------------------------------------------------------------------------------------
class RingModel:
    def __init__(self, frame_bytes, ring_size):
        assert ring_size >= frame_bytes > 0
        self.F = frame_bytes
        self.R = ring_size
        self.n = ring_size // frame_bytes
        self.tail = ring_size - self.n * frame_bytes
        self.reset()

    def reset(self):
        self.out = 0          # reserved, not yet released frames
        self.alloc = 0        # next slot
        self.ovf = False
        self.seq = 0          # accepted frames since reset
        self.pend = 0         # ACK bytes not yet worth a frame
        self.wrapped = False  # an accepted frame has been placed after the allocation pointer wrapped

    def free(self):
        return self.R - self.out * self.F

    def full(self):
        return self.out >= self.n

    def vs(self):
        """a VS arrives: returns (accepted, slot_offset)"""
        if self.out < self.n:
            off = self.alloc * self.F
            if self.alloc == 0 and self.seq > 0:
                self.wrapped = True       # slot 0 is used again: the allocation pointer has skipped the ring tail
            self.alloc += 1
            if self.alloc >= self.n:
                self.alloc = 0
            self.out += 1
            self.seq += 1
            return True, off
        self.ovf = True
        return False, 0

    def ack(self, nbytes):
        self.pend += nbytes
        while self.pend >= self.F and self.out > 0:
            self.pend -= self.F
            self.out -= 1

    def tail_cnt_in_ack(self, nbytes):
        """number of frames released by an ACK of `nbytes` that sit at slot 0 of a later lap (accepted index >= nslots and a
        multiple of nslots): a design that counts the skipped ring tail as used until an ACK covers it ('wrap gap' policy) wants
        that ACK to include the tail; a design that does not count it wants exactly FRAME_BYTES.  The testbench learns which
        one it is from free_bytes at the first wrap and adds the tail to those ACKs only for the first kind."""
        if self.tail == 0:
            return 0
        pend, out, idx, cnt = self.pend + nbytes, self.out, self.seq - self.out, 0
        while pend >= self.F and out > 0:
            if idx >= self.n and idx % self.n == 0:
                cnt += 1
            pend -= self.F
            out -= 1
            idx += 1
        return cnt

    def free_alt(self):
        """value an implementation that keeps the skipped ring tail accounted as used would show (after a wrap)"""
        if self.wrapped and self.tail:
            return self.free() - self.tail
        return -1


class BruteRing:
    """second, independent formulation used only by the self test: byte granular contiguous allocator with wrap to the
    ring start when the remaining tail cannot hold a frame (in-order release), no slot arithmetic"""

    def __init__(self, frame_bytes, ring_size):
        self.F, self.R = frame_bytes, ring_size
        self.live = []          # (start, end) of outstanding frames, in order
        self.head = 0           # next free byte
        self.ovf = False

    def vs(self):
        start = self.head
        if start + self.F > self.R:
            start = 0           # must not straddle the end of the ring
        # the new region may not overlap an outstanding frame
        for (s, e) in self.live:
            if start < e and s < start + self.F:
                self.ovf = True
                return False, 0
        self.live.append((start, start + self.F))
        self.head = start + self.F
        if self.head >= self.R:
            self.head = 0
        return True, start

    def ack(self, nbytes):
        k = nbytes // self.F
        for _ in range(k):
            if self.live:
                self.live.pop(0)


# ----------------------------------------------------------------------------------------------------------------
# script (plan) builder
# ----------------------------------------------------------------------------------------------------------------
OP_END, OP_FRAME, OP_ACK, OP_CHECK, OP_WAIT, OP_SINK, OP_RESET, OP_NOTE = 0, 1, 2, 3, 4, 5, 6, 7
OPNAME = {0: 'END', 1: 'FRAME', 2: 'ACK', 3: 'CHECK', 4: 'WAIT', 5: 'SINK', 6: 'RESET', 7: 'NOTE'}
NFIELD = 16

# FRAME modes
M_DROP, M_NORMAL, M_LOSSY, M_INTR = 0, 1, 2, 3


class PlanBuilder:
    def __init__(self, geom, kind='writer'):
        g = GEOMS[geom]
        self.kind = kind
        self.skews = [0, 7, -7, 29, -29, 3, -3]
        self.nreset = 0
        self.name = geom
        self.W, self.H, self.R = g['W'], g['H'], g['RING']
        self.F = self.W * self.H * 2
        self.BEATS = self.F // BEAT_BYTES
        self.ring = RingModel(self.F, self.R)
        self.n = self.ring.n
        self.rows = []
        self.lst = []
        self.npat = 0
        self.nframes = 0

    # -- low level
    def emit(self, op, args, text):
        row = [op] + list(args) + [0] * (NFIELD - 1 - len(args))
        assert len(row) == NFIELD
        self.rows.append(row)
        self.lst.append("%4d  %-5s %s" % (len(self.rows) - 1, OPNAME[op], text))

    def note(self, ep, text):
        self.emit(OP_NOTE, [ep], "---- episode %d: %s" % (ep, text))

    # -- steps
    def reset(self, cycles=4, skew=None, which=0):
        if skew is None:
            # the bridge plans release the two domain resets at different times (DMA side later / earlier by `skew`
            # camera clocks); the writer plan has one domain only
            skew = self.skews[self.nreset % len(self.skews)] if self.kind == 'bridge' else 0
        self.nreset += 1
        self.ring.reset()
        self.emit(OP_RESET, [cycles, skew, which], "reset %d clocks (release skew %d, which %d)" % (cycles, skew, which))

    def wait(self, cycles):
        self.emit(OP_WAIT, [cycles], "wait %d" % cycles)

    def sink(self, mode, maxburst=0):
        self.emit(OP_SINK, [mode, maxburst], "sink mode %d maxburst %d" % (mode, maxburst))

    def ack_field(self, nbytes):
        """ACK length field of the script: nbytes, or -(nbytes + (k << 24)) when the ACK releases k frames whose ring tail gap
        a wrap-gap design expects in the ACK (the testbench adds k*TAIL only if the design counts the tail)"""
        cnt = self.ring.tail_cnt_in_ack(nbytes)
        return -(nbytes + (cnt << 24)) if cnt else nbytes

    def ack(self, nbytes, repeat=1, gap=0):
        fld = self.ack_field(nbytes)
        for r in range(repeat):
            if r > 0:
                assert self.ack_field(nbytes) == fld, "back to back ACK pulses must release the same kind of frames"
            self.ring.ack(nbytes)
        self.emit(OP_ACK, [fld, repeat, gap], "ack %d B%s x%d gap %d" %
                  (nbytes, " (+ring tail gap if the design counts it)" if fld < 0 else "", repeat, gap))

    def check(self, wait=40, busy=0, fifo_empty=None, fifo_full=None):
        if self.kind == 'bridge':
            fifo_empty = 1 if fifo_empty is None else fifo_empty
            fifo_full = 0 if fifo_full is None else fifo_full
        fifo_empty = -1 if fifo_empty is None else fifo_empty
        fifo_full = -1 if fifo_full is None else fifo_full
        free = self.ring.free()
        alt = self.ring.free_alt()
        self.emit(OP_CHECK, [free, 1 if self.ring.ovf else 0, busy, wait, 1 if self.ring.full() else 0,
                             fifo_empty, fifo_full, alt],
                  "idle check free=%d (alt %d) ovf=%d busy=%d ring_full=%d fifo_empty=%d fifo_full=%d" %
                  (free, alt, 1 if self.ring.ovf else 0, busy, 1 if self.ring.full() else 0, fifo_empty, fifo_full))

    def frame(self, prof, ack_len=0, ack_anchor=-1, stall_beat=-1, stall_cycles=0, lossy=False,
              rst_at=-1, rst_cycles=0, min_prefix=0):
        """one camera frame.  ack_anchor: -1 none, -2 same clock as the VS, >=0 pixel index at which the ACK is given"""
        pat = self.npat
        self.npat += 1
        self.nframes += 1
        if ack_anchor == -2:
            assert not self.ring.full(), "ACK in the VS clock is only used while the ring has space"
        interrupted = rst_at != -1
        if interrupted:
            # the frame is reserved (VS seen) unless the reset hits first; the plan only uses it for reset testing
            # and restarts the ring model after it, the interrupted frame is never checked
            mode = M_INTR
            accepted, off = True, 0
            self.ring.reset()
            free_vs, ovf_vs, seq = -1, -1, -1
            free_alt = -1
        else:
            accepted, off = self.ring.vs()
            ack_fld = ack_len
            if ack_anchor == -2:
                ack_fld = self.ack_field(ack_len)
                self.ring.ack(ack_len)
            free_vs = self.ring.free()
            free_alt = self.ring.free_alt()
            ovf_vs = 1 if self.ring.ovf else 0
            seq = self.ring.seq if accepted else -1
            if not accepted:
                mode = M_DROP
            else:
                mode = M_LOSSY if lossy else M_NORMAL
            if ack_anchor >= 0:
                ack_fld = self.ack_field(ack_len)
                self.ring.ack(ack_len)
        if interrupted:
            ack_fld = ack_len
        args = [pat, PROF[prof] if isinstance(prof, str) else prof, mode, off, seq, free_vs, ack_fld, ack_anchor,
                stall_beat, stall_cycles, ovf_vs, rst_at, rst_cycles, min_prefix, free_alt]
        self.emit(OP_FRAME, args,
                  "frame pat=%d prof=%s mode=%s base_off=%d seq_ord=%d free@vs=%d(alt %d) ack=%d@%d stall=%d@%d ovf=%d rst=%d/%d prefix>=%d" %
                  (pat, PROF_NAME[args[1]], ['DROP', 'NORMAL', 'LOSSY', 'INTR'][mode], off, seq, free_vs, free_alt,
                   ack_fld, ack_anchor, stall_cycles, stall_beat, ovf_vs, rst_at, rst_cycles, min_prefix))
        return accepted

    def pipelined(self, prof, nframes, lag_ack=True):
        """firmware style flow: the oldest completed frame is ACKed in the middle of the frame that fills the ring
        (n >= 2), otherwise (n == 1) between the frames"""
        mid = (self.W * self.H) // 2
        for _ in range(nframes):
            if self.n >= 2:
                if self.ring.out + 1 >= self.n:
                    self.frame(prof, ack_len=self.F, ack_anchor=mid)
                else:
                    self.frame(prof)
            else:
                if self.ring.out >= 1:
                    self.ack(self.F)
                self.frame(prof)
                self.check()

    def finish(self):
        self.emit(OP_END, [], "end")

    def write(self, outdir, tag):
        os.makedirs(outdir, exist_ok=True)
        with open(os.path.join(outdir, "%s_%s.txt" % (tag, self.name)), "w") as f:
            f.write("P10CAMPLAN 1 %d %d %d %d %d %d\n" % (self.W, self.H, self.R, self.n, self.npat, len(self.rows)))
            for r in self.rows:
                f.write(" ".join(str(x) for x in r) + "\n")
        with open(os.path.join(outdir, "listing_%s_%s.txt" % (tag, self.name)), "w") as f:
            f.write("geometry %s: W=%d H=%d frame=%d B beats/frame=%d ring=%d B nslots=%d tail=%d B patterns=%d steps=%d\n" %
                    (self.name, self.W, self.H, self.F, self.BEATS, self.R, self.n, self.ring.tail, self.npat,
                     len(self.rows)))
            f.write("\n".join(self.lst) + "\n")


def build_writer_plan(geom, kind):
    """kind 'writer' (single clock ring writer) or 'bridge' (writer + async FIFO, DMA side sink)"""
    pb = PlanBuilder(geom, kind)
    n, F = pb.n, pb.F
    W, H = pb.W, pb.H
    small = (pb.BEATS < 512)           # geometries with frames shorter than the 512 beat FIFO
    lite = (not small) and kind == 'bridge'     # big frames on the bridge: only the FIFO relevant episodes, FAST profile
    rp = 'FAST' if lite else 'SLOW3'
    # ---- E0 reset state
    pb.note(0, "state after reset")
    pb.reset()
    pb.check()
    # ---- E1 fill the ring, wrap to the start, keep it full by ACKing the oldest frame before every VS
    pb.note(1, "fill %d slots without ACK, then wrap (frame %d must restart at the ring base)" % (n, n + 1))
    for _ in range(n):
        pb.frame(rp)
        pb.check()
    for _ in range(2 * n + 1):
        pb.ack(F)
        pb.check()
        pb.frame(rp)
        pb.check()
    # ---- E2 overflow while the ring is full, sticky flag, recovery after an ACK
    pb.note(2, "VS on a full ring: dropped, overflow sticky; recovery after ACK")
    pb.frame(rp)
    pb.check()
    pb.frame(rp)
    pb.check()
    pb.ack(F)
    pb.check()
    pb.frame(rp)
    pb.check()
    pb.ack(F)
    pb.frame(rp)
    pb.check()
    # ---- E3 firmware style pipelined flow, ACK in the middle of the next frame
    if lite:
        pb.note(3, "pipelined ACK in the middle of the filling frame, %d frames" % (n + 2))
        pb.reset()
        pb.check()
        pb.pipelined(rp, n + 2)
        pb.check()
    elif n >= 2:
        pb.note(3, "pipelined ACK in the middle of the filling frame, %d frames" % (3 * n + 2))
        pb.reset()
        pb.check()
        pb.pipelined(rp, 3 * n + 2)
        pb.check()
        # ---- E4 one ACK that releases two frames
        pb.note(4, "ACK of two frames at once")
        pb.reset()
        for _ in range(n):
            pb.frame(rp)
        pb.check()
        pb.ack(2 * F)
        pb.check()
        pb.frame(rp)
        pb.frame(rp)
        pb.check()
        # ---- E5 ACK in the same clock as VS
        pb.note(5, "ACK in the same clock as the VS")
        pb.reset()
        pb.frame(rp)
        pb.frame(rp, ack_len=F, ack_anchor=-2)
        pb.check()
        pb.frame(rp)
        pb.check()
        # ---- E6 back to back ACK pulses
        pb.note(6, "two back-to-back ACK pulses")
        pb.reset()
        for _ in range(n):
            pb.frame(rp)
        pb.ack(F, repeat=2, gap=0)
        pb.check()
        pb.frame(rp)
        pb.frame(rp)
        pb.check()
    else:
        pb.note(3, "single slot ring: every frame needs the previous ACK")
        pb.reset()
        pb.check()
        pb.pipelined(rp, 4)
    # ---- E7 never-stopping sources (VM-12): data must come through whatever the camera timing is
    ep = 10
    profs = ['FAST', 'ZERO'] if lite else ['FAST', 'ZERO', 'DVP2', 'RAND', 'TIGHT', 'LONGVS']
    for prof in profs:
        pb.note(ep, "never-stopping source, profile %s, sink always ready" % prof)
        ep += 1
        pb.reset()
        pb.sink(0)
        pb.pipelined(prof, n + 3 if n >= 2 else 3)
        pb.check()
    for prof in (['FAST'] if lite else ['FAST', 'ZERO']):
        pb.note(ep, "never-stopping source, profile %s, sink with random short stalls" % prof)
        ep += 1
        pb.reset()
        pb.sink(2, 8)
        pb.pipelined(prof, n + 3 if n >= 2 else 3)
        pb.check()
        pb.sink(1, 1)
        pb.pipelined(prof, 2 if n >= 2 else 1)
        pb.check()
    pb.sink(0)
    # ---- E8 short sink stall must not lose anything with a never-stopping source
    pb.note(20, "12 clock sink stall at beat 3, never-stopping source")
    pb.reset()
    if n >= 2:
        pb.frame('FAST', stall_beat=3, stall_cycles=12)
        pb.frame('FAST', stall_beat=min(5, pb.BEATS - 2), stall_cycles=10)
        pb.check()
    else:
        pb.frame('FAST', stall_beat=3, stall_cycles=12)
        pb.check()
    # ---- E9 long stall: graceful overrun, recovery on the next frame (lossy frame is allowed to lose beats)
    if small or kind == 'writer':
        pb.note(21, "long sink stall (overrun), then recovery")
        pb.reset()
        sb = 3
        cyc = max(600, (pb.BEATS - 8) * 8)
        cyc = min(cyc, 1500)
        if pb.BEATS > 12:
            pb.frame('FAST', stall_beat=sb, stall_cycles=cyc, lossy=True, min_prefix=1)
            if n >= 2:
                pb.ack(F)
            else:
                pb.ack(F)
            pb.check()
            pb.frame('FAST')
            pb.check()
            pb.frame('ZERO')
            pb.check()
    if kind == 'bridge':
        pb.note(22, "DMA stalled from the frame start: FIFO fills, overrun, drain, recovery")
        pb.reset()
        if pb.BEATS > 600:
            cyc = 40000
            pb.frame('FAST', stall_beat=0, stall_cycles=cyc, lossy=True, min_prefix=512)
            pb.ack(F)
            pb.check(wait=2000, fifo_empty=1, fifo_full=0)
            pb.frame('FAST')
            pb.check(fifo_empty=1, fifo_full=0)
            pb.frame('ZERO')
            pb.check(fifo_empty=1, fifo_full=0)
    # ---- E10 reset in the middle of things
    pb.note(30, "reset in the middle of a frame (partial beat in the packer), then clean frames")
    midpix = (W * H) // 2 + 3
    for rst_at in (5, midpix, W * H - 2, -2):
        pb.reset()
        pb.sink(0)
        pb.frame('FAST', rst_at=rst_at, rst_cycles=3)
        pb.wait(200)
        pb.check()
        pb.frame('FAST')
        pb.check()
        pb.frame('ZERO')
        pb.check()
    if pb.BEATS > 12:
        pb.note(31, "reset while the sink is stalled and beats are queued, then clean frames")
        pb.reset()
        pb.frame('FAST', stall_beat=4, stall_cycles=800, rst_at=4 * BEAT_PIX + 40, rst_cycles=2)
        pb.wait(1000)
        pb.check()
        pb.frame('FAST')
        pb.check()
    if kind == 'bridge' and not lite:
        pb.note(40, "single-domain resets (observation only: INTERFACE.md section 5 defines one synchronous reset per module)")
        for which in (1, 2):
            pb.reset()
            pb.sink(0)
            pb.frame(rp)
            pb.check()
            pb.reset(which=which)         # the testbench restores a full reset after observing
            pb.frame(rp)
            pb.check()
    pb.finish()
    return pb


def build_full_plan(kind, slow=False):
    """reduced plans of the real 1280x720 / 8 MiB geometry.
       slow=False ('gfull'): 7 frames (5 FAST, 2 ZERO), never-stopping camera, firmware style pipelined ACK;
       slow=True ('gfulls'): 6 SLOW3 frames (one pixel every 3 clocks: the C1 loss of the as-built writer cannot occur), i.e. a
       full-size ring wrap run that isolates the ring policy; in both the fifth frame must wrap to the ring base."""
    pb = PlanBuilder('gfulls' if slow else 'gfull')
    pb.note(0, "state after reset")
    pb.reset()
    pb.check()
    if slow:
        pb.note(1, "6 slow 1280x720 frames, fifth frame wraps to the ring base")
        pb.sink(0)
        pb.pipelined('SLOW3', 6)
    else:
        pb.note(1, "7 never-stopping 1280x720 frames, fifth frame wraps to the ring base")
        pb.sink(0)
        pb.pipelined('FAST', 5)
        pb.pipelined('ZERO', 2)
    pb.check()
    pb.finish()
    return pb


def build_stream_plan(geom):
    """integration script (tb_p10_camera_stream):
         FRAME  a1=pat a2=prof a3=accept a4=base_off a5=seq_ord a6=consume
                consume 1: the consumer reads the frame back from the DDR model and ACKs it before the next VS;
                        2: ... during the next frame (firmware lag of one frame); 0: kept until ACKALL
         ACKALL a1=gap   consume + ACK every outstanding frame, oldest first, `gap` clocks apart
         RESET / NOTE / END
       The consumer compares the DDR content of a frame with beats_<geom>.hex at consume time."""
    pb = PlanBuilder(geom)
    n, F = pb.n, pb.F
    rows, lst = [], []
    ring = RingModel(F, pb.R)
    state = {'npat': 0, 'pending': 0}

    def emit(op, a, text):
        rows.append([op] + a + [0] * (NFIELD - 1 - len(a)))
        lst.append("%4d  %-6s %s" % (len(rows) - 1, {1: 'FRAME', 2: 'ACKALL', 3: 'END', 4: 'RESET', 5: 'NOTE'}[op], text))

    def frame(prof, consume, hic=None):
        """hic = (beat, dma clocks): the DMA sink is stalled after `beat` beats of this frame for that long (the testbench
        clamps the stall to 70 % of the FIFO depth worth of camera time)"""
        accepted, off = ring.vs()
        for _ in range(state['pending']):
            ring.ack(F)
        state['pending'] = 0
        pat = state['npat']
        state['npat'] += 1
        if accepted:
            if consume == 1:
                ring.ack(F)
            elif consume == 2:
                state['pending'] += 1
        hb, hc = hic if hic else (-1, 0)
        emit(1, [pat, PROF[prof], 1 if accepted else 0, off, ring.seq if accepted else -1, consume, hb, hc],
             "frame pat=%d prof=%s accept=%d base_off=%d seq_ord=%d consume=%d dma_hiccup=%d@%d" %
             (pat, prof, 1 if accepted else 0, off, ring.seq if accepted else -1, consume, hc, hb))

    def ackall(gap=50):
        for _ in range(state['pending']):
            ring.ack(F)
        state['pending'] = 0
        ring.ack(ring.out * F)
        emit(2, [gap], "consume and ACK all outstanding frames (gap %d)" % gap)

    def reset():
        ring.reset()
        state['pending'] = 0
        emit(4, [], "reset")

    if geom == 'gfull':
        emit(5, [1], "S1 six 1280x720 frames, consumer lags by one frame, fifth frame wraps")
        reset()
        for prof in ('FAST', 'ZERO', 'FAST', 'FAST', 'ZERO', 'FAST'):
            frame(prof, 2)
        ackall()
        emit(3, [], "end")
        return pb, rows, lst, state['npat']
    emit(5, [1], "S1 sustained: consumer lags by one frame (or none), ring wraps several times")
    reset()
    profs = ('FAST', 'FAST', 'ZERO', 'FAST', 'DVP2', 'ZERO', 'FAST', 'RAND', 'ZERO', 'FAST', 'FAST', 'ZERO',
             'FAST', 'ZERO', 'DVP2', 'FAST')
    hic_cyc = min(6000, 300 + 12 * pb.BEATS)
    for i, prof in enumerate(profs):
        hic = (pb.BEATS // 4, hic_cyc) if i in (3, 8) else None
        frame(prof, 2 if (n >= 2 and i % 3 != 2) else 1, hic)
    ackall()
    emit(5, [2], "S2 ring fill without ACK, overflow, recovery, wrap")
    reset()
    for _ in range(n):
        frame('FAST', 0)
    frame('FAST', 0)            # dropped
    ackall()
    for i in range(n + 2):
        frame('ZERO' if i % 2 else 'FAST', 1)
    emit(3, [], "end")
    return pb, rows, lst, state['npat']


def write_stream_plan(geom, outdir):
    pb, rows, lst, npat = build_stream_plan(geom)
    os.makedirs(outdir, exist_ok=True)
    with open(os.path.join(outdir, "splan_%s.txt" % geom), "w") as f:
        f.write("P10CAMSPLAN 1 %d %d %d %d %d %d\n" % (pb.W, pb.H, pb.R, pb.n, npat, len(rows)))
        for r in rows:
            f.write(" ".join(str(x) for x in r) + "\n")
    with open(os.path.join(outdir, "listing_splan_%s.txt" % geom), "w") as f:
        f.write("geometry %s: W=%d H=%d frame=%d B ring=%d nslots=%d patterns=%d steps=%d\n" %
                (geom, pb.W, pb.H, pb.F, pb.R, pb.n, npat, len(rows)))
        f.write("\n".join(lst) + "\n")
    return npat


def write_beats(geom, npat, outdir):
    g = GEOMS[geom]
    os.makedirs(outdir, exist_ok=True)
    path = os.path.join(outdir, "beats_%s.hex" % geom)
    nb = 0
    with open(path, "w") as f:
        for p in range(npat):
            for b in pack_beats(frame_pixels(p, g['W'], g['H'])):
                f.write("%064x\n" % b)
                nb += 1
    return nb


# ----------------------------------------------------------------------------------------------------------------
# self test
# ----------------------------------------------------------------------------------------------------------------
CHECKS = 0
ERRORS = 0


def check(cond, msg):
    global CHECKS, ERRORS
    CHECKS += 1
    if not cond:
        ERRORS += 1
        print("CAMREF: MISMATCH " + msg)


def selftest():
    # facts of the real geometry (Spec ICD D.7)
    g = GEOMS['gfull']
    F = g['W'] * g['H'] * 2
    check(F == 1843200, "frame bytes of 1280x720 RGB565 = %d" % F)
    check(g['RING'] // F == 4, "4 frames fit the 8 MiB ring")
    check(g['RING'] - 4 * F == 1015808, "ring tail 1,015,808 B")
    check(F // BEAT_BYTES == 57600, "beats per frame")
    check(1280 * 2 // BEAT_BYTES == 80, "80 beats per 2560 B line")
    # pixel function is a bijection on a 65536 window and differs between patterns
    seen = set()
    for i in range(65536):
        seen.add(pixel(0, i))
    check(len(seen) == 65536, "pixel(pat, i) is a bijection of i inside a 65536 window")
    seen2 = set(pixel(0, i) for i in range(65536, 131072))
    check(len(seen2) == 65536, "second window is a bijection too")
    diff = sum(1 for i in range(65536) if pixel(0, i) != pixel(1, i))
    check(diff > 65000, "patterns 0 and 1 differ in %d of 65536 pixels" % diff)
    # window to window: the stream is not periodic with period 65536
    same = sum(1 for i in range(65536) if pixel(0, i) == pixel(0, i + 65536))
    check(same < 1000, "stream not periodic (equal %d)" % same)
    # pack / unpack, pixel position in the beat
    px = [pixel(3, i) for i in range(64)]
    bt = pack_beats(px)
    check(unpack_beats(bt) == px, "pack/unpack roundtrip")
    check(((bt[1] >> (16 * 5)) & 0xFFFF) == px[16 + 5], "pixel 21 is bits [95:80] of beat 1")
    check((bt[0] & 0xFFFF) == px[0] and (bt[0] >> 240) == px[15], "pixel 0 low half word, pixel 15 top half word")
    # hex line width
    check(len("%064x" % bt[0]) == 64, "64 hex digits per beat")
    # ring policy: slot model against the independent byte granular allocator, constant frame size, in-order ACK
    import random
    rnd = random.Random(12345)
    for (frame, ring) in ((1792, 8192), (2048, 8192), (512, 1024), (2880, 8192), (512, 512), (32768, 131072),
                          (1843200, 8 * 1024 * 1024), (128, 640), (64, 4096)):
        a, b = RingModel(frame, ring), BruteRing(frame, ring)
        for step in range(4000):
            if rnd.random() < 0.55:
                ra, rb = a.vs(), b.vs()
                check(ra == rb, "slot vs byte allocator frame=%d ring=%d step %d: %s vs %s" % (frame, ring, step, ra, rb))
                if ra[0]:
                    check(ra[1] + frame <= ring, "frame never straddles the ring end")
                    check(ra[1] % frame == 0, "slot aligned")
            else:
                k = rnd.choice((1, 1, 1, 2))
                k = min(k, a.out)
                a.ack(k * frame)
                b.ack(k * frame)
            check(a.out == len(b.live), "outstanding count")
            check(a.free() >= 0 and a.free() <= ring, "free_bytes range")
    # tail gap marking of the ACKs: only the ACK that releases a frame at slot 0 of a later lap carries it
    rt = RingModel(1792, 8192)
    for _ in range(4):
        rt.vs()
    check(rt.tail_cnt_in_ack(1792) == 0, "ACK of frame 0 (slot 0, first lap) has no tail")
    rt.ack(1792)
    rt.vs()                                   # accepted index 4: slot 0 of the second lap
    for k in (1, 2, 3):
        check(rt.tail_cnt_in_ack(1792) == 0, "ACK of frame %d has no tail" % k)
        rt.ack(1792)
    check(rt.tail_cnt_in_ack(1792) == 1, "ACK of the frame at slot 0 of the second lap carries the tail gap")
    check(rt.tail_cnt_in_ack(2 * 1792) == 1, "two frame ACK starting at that frame carries it once")
    check(RingModel(2048, 8192).tail_cnt_in_ack(2048) == 0, "no tail, nothing to carry")
    # sticky overflow, wrap
    r = RingModel(1792, 8192)
    offs = [r.vs()[1] for _ in range(4)]
    check(offs == [0, 1792, 3584, 5376], "first four bases")
    check(r.vs() == (False, 0) and r.ovf, "fifth VS without ACK is dropped, overflow set")
    r.ack(1792)
    check(r.vs() == (True, 0), "fifth frame after ACK restarts at the ring base")
    check(r.free() == 8192 - 4 * 1792 and r.free_alt() == 8192 - 4 * 1792 - 1024, "free / alt after wrap")
    check(r.seq == 5, "seq counts accepted frames")
    # plan generation: every geometry, structural checks
    for gm in ('ga', 'gb', 'gd', 'gg', 'gf', 'ge'):
        for kind in ('writer', 'bridge'):
            pb = build_writer_plan(gm, kind)
            ops = [row[0] for row in pb.rows]
            check(ops[-1] == OP_END, "%s/%s ends with END" % (gm, kind))
            check(all(len(row) == NFIELD for row in pb.rows), "%s/%s row width" % (gm, kind))
            nfr = sum(1 for o in ops if o == OP_FRAME)
            check(nfr == pb.nframes and pb.npat == nfr, "%s/%s pattern numbering" % (gm, kind))
            # replay the plan on a fresh ring model and compare every expectation stored in it
            rr = RingModel(pb.F, pb.R)
            for row in pb.rows:
                op, a = row[0], row[1:]
                if op == OP_RESET:
                    rr.reset()
                elif op == OP_ACK:
                    fld = a[0]
                    nb = fld if fld >= 0 else (-fld) & 0xFFFFFF
                    check(fld >= 0 or (((-fld) >> 24) >= 1 and pb.ring.tail > 0), "%s/%s tail marked ACK only with a ring tail" % (gm, kind))
                    check(nb % pb.F == 0, "%s/%s ACK length is whole frames" % (gm, kind))
                    for _ in range(a[1]):
                        rr.ack(nb)
                elif op == OP_FRAME:
                    if a[2] == M_INTR:
                        rr.reset()
                        continue
                    acc, off = rr.vs()
                    af = a[6] if a[6] >= 0 else (-a[6]) & 0xFFFFFF
                    if a[7] == -2:
                        rr.ack(af)
                    check((a[2] == M_DROP) == (not acc), "%s/%s drop flag" % (gm, kind))
                    if acc:
                        check(a[3] == off, "%s/%s base offset" % (gm, kind))
                        check(a[4] == rr.seq, "%s/%s seq" % (gm, kind))
                        check(off + pb.F <= pb.R, "%s/%s frame inside ring" % (gm, kind))
                    check(a[5] == rr.free(), "%s/%s free at vs" % (gm, kind))
                    check(a[10] == (1 if rr.ovf else 0), "%s/%s ovf at vs" % (gm, kind))
                    if a[7] >= 0:
                        rr.ack(af)
                elif op == OP_CHECK:
                    check(a[0] == rr.free() and a[1] == (1 if rr.ovf else 0), "%s/%s check row" % (gm, kind))
    # the plan of every geometry contains the wrap: the (nslots+1)-th accepted frame after a reset sits at the ring base
    for gm in ('ga', 'gb', 'gd', 'gg', 'gf', 'ge'):
        pb = build_writer_plan(gm, 'writer')
        acc = 0
        wraps = 0
        for row in pb.rows:
            if row[0] == OP_RESET:
                acc = 0
            elif row[0] == OP_FRAME and row[3] == M_INTR:
                acc = 0
            elif row[0] == OP_FRAME and row[3] in (M_NORMAL, M_LOSSY):
                acc += 1
                check(row[5] == acc, "%s: accepted frame %d carries seq_ord %d" % (gm, acc, row[5]))
                check(row[4] == ((acc - 1) % pb.n) * pb.F, "%s: base of accepted frame %d is slot (acc-1) mod nslots" % (gm, acc))
                if acc == pb.n + 1:
                    wraps += 1
                    check(row[4] == 0, "%s: frame %d restarts at the ring base (base_off %d)" % (gm, acc, row[4]))
        check(wraps >= 1, "%s: plan reaches the (nslots+1)-th accepted frame (%d times)" % (gm, wraps))
    for slow in (False, True):
        pbf = build_full_plan('writer', slow)
        offs = [r[4] for r in pbf.rows if r[0] == OP_FRAME and r[3] == M_NORMAL]
        check(offs[:6] == [0, 1843200, 3686400, 5529600, 0, 1843200], "gfull(slow=%s) plan bases %s" % (slow, offs[:6]))
    # beats of a small frame: spot check of the pack
    px = frame_pixels(0, 64, 4)
    check(len(pack_beats(px)) == 16, "64x4 frame is 16 beats")
    print("CAMREF: %s checks=%d errors=%d" % ("PASS" if ERRORS == 0 else "FAIL", CHECKS, ERRORS))
    return 0 if ERRORS == 0 else 1


def info():
    for k, g in GEOMS.items():
        F = g['W'] * g['H'] * 2
        print("%-6s W=%-5d H=%-4d ring=%-8d frame=%-8d beats=%-6d nslots=%d tail=%d" %
              (k, g['W'], g['H'], g['RING'], F, F // BEAT_BYTES, g['RING'] // F, g['RING'] - (g['RING'] // F) * F))
    return 0


def gen(outdir, geoms, kinds):
    summary = []
    for gm in geoms:
        npat_max = 0
        if kinds in ('writer', 'all'):
            pb = build_full_plan('writer', gm == 'gfulls') if gm in ('gfull', 'gfulls') else build_writer_plan(gm, 'writer')
            pb.write(outdir, 'plan')
            npat_max = max(npat_max, pb.npat)
            summary.append("%s writer steps=%d patterns=%d" % (gm, len(pb.rows), pb.npat))
        if kinds in ('bridge', 'all'):
            pb = build_full_plan('bridge', gm == 'gfulls') if gm in ('gfull', 'gfulls') else build_writer_plan(gm, 'bridge')
            pb.write(outdir, 'bplan')
            npat_max = max(npat_max, pb.npat)
            summary.append("%s bridge steps=%d patterns=%d" % (gm, len(pb.rows), pb.npat))
        if kinds in ('stream', 'all'):
            npat_max = max(npat_max, write_stream_plan(gm, outdir))
            summary.append("%s stream patterns=%d" % (gm, npat_max))
        nb = write_beats(gm, npat_max, outdir)
        summary.append("%s beats=%d (%d patterns)" % (gm, nb, npat_max))
    print("\n".join(summary))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd')
    sub.add_parser('selftest')
    sub.add_parser('info')
    g = sub.add_parser('gen')
    g.add_argument('--out', required=True)
    g.add_argument('--geom', default='ga,gb,gd,gg,gf')
    g.add_argument('--kind', default='all', choices=['writer', 'bridge', 'stream', 'all'])
    a = ap.parse_args(argv)
    if a.cmd == 'selftest':
        return selftest()
    if a.cmd == 'info':
        return info()
    if a.cmd == 'gen':
        return gen(a.out, a.geom.split(','), a.kind)
    ap.print_help()
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
