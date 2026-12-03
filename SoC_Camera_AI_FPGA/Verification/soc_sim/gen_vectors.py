"""Vector generator for the eits_engine_top testbench (V0 self-test slice).

Writes <out>/vectors.hex: NJOBS jobs of JOB_WORDS 32-bit words each (one hex word per line, for
$readmemh). The expected results come from an independent Python model of the RTL semantics:
  * ACC: bias + sum over K blocks of 16 S8*S8 products per PE, wrapping S32, with a sticky overflow
    flag evaluated at every block (eits_mac_pe: total[32] != total[31]);
  * RQ8 / SCALED32: scripts/requant_scalar_reference.py::requant_s8 (RNE of acc*M/2^shift, clamp);
    shift > 55 => 0 with error; SCALED32 = RNE result when it fits S32 else 0 with error.
Usage: python3 -B gen_vectors.py OUTDIR
"""
import importlib.util
import os
import random
import sys

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", ".."))
spec = importlib.util.spec_from_file_location(
    "requant_ref", os.path.join(REPO, "scripts", "requant_scalar_reference.py"))
ref = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ref)

JOB_WORDS = 1 + 12 + 12 + 12 + 128 + 192 + 256   # stcfg, bias, rqm, rqsh, src, wgt, expected
M32 = 0xFFFFFFFF


def s8(x):
    return x - 256 if x >= 128 else x


def wrap32(x):
    x &= M32
    return x - (1 << 32) if x & 0x80000000 else x


def rne_full(acc, mult, shift):
    """Exact RNE of acc*mult/2^shift (no clamp); shift in 0..55."""
    product = acc * mult
    if shift == 0:
        return product
    mag = -product if product < 0 else product
    q, r = divmod(mag, 1 << shift)
    half = 1 << (shift - 1)
    if r > half or (r == half and (q & 1)):
        q += 1
    return -q if product < 0 else q


def make_job(rng, npix, kblk, relu, skip_rq, mode):
    """Returns the word list for one job. mode picks the data flavour."""
    k = kblk  # number of blocks (1..4)
    # data: src[pix][blk][16], wgt[blk][pe][16]
    if mode == "min":
        src = [[[-128] * 16 for _ in range(4)] for _ in range(8)]
        wgt = [[[-128] * 16 for _ in range(12)] for _ in range(4)]
    elif mode == "max":
        src = [[[127] * 16 for _ in range(4)] for _ in range(8)]
        wgt = [[[127] * 16 for _ in range(12)] for _ in range(4)]
    else:
        src = [[[rng.randint(-128, 127) for _ in range(16)] for _ in range(4)] for _ in range(8)]
        wgt = [[[rng.randint(-128, 127) for _ in range(16)] for _ in range(12)] for _ in range(4)]
    if mode == "overflow":
        bias = [2147483000 if rng.random() < 0.7 else rng.randint(-1000, 1000) for _ in range(12)]
        for b in range(4):
            for p in range(12):
                wgt[b][p] = [127] * 16
        for pix in range(8):
            for b in range(4):
                src[pix][b] = [127] * 16
    elif mode == "neg_overflow":
        bias = [-2147483000] * 12
        for b in range(4):
            for p in range(12):
                wgt[b][p] = [127] * 16
        for pix in range(8):
            for b in range(4):
                src[pix][b] = [-128] * 16
    else:
        bias = [rng.randint(-(1 << 20), 1 << 20) for _ in range(12)]
    # requant parameters
    if mode == "shift0":
        mult = [rng.randint(0, 255) for _ in range(12)]
        shift = [0] * 12
    elif mode == "shift55":
        mult = [rng.randint(0, 0xFFFFFF) for _ in range(12)]
        shift = [55] * 12
    elif mode == "shift56":
        mult = [rng.randint(1, 0xFFFFFF) for _ in range(12)]
        shift = [56 if i % 3 == 0 else rng.randint(0, 55) for i in range(12)]
    elif mode == "mmax":
        mult = [0xFFFFFF] * 12
        shift = [rng.randint(20, 55) for _ in range(12)]
    elif mode == "ties":
        # choose M = 1 and shift so that acc*M/2^shift lands on halves often: use shifts 1..4 and
        # accumulate values that are odd multiples of 2^(shift-1)
        mult = [1] * 12
        shift = [rng.randint(1, 4) for _ in range(12)]
    else:
        mult = [rng.randint(0, 0xFFFFFF) for _ in range(12)]
        shift = [rng.randint(0, 55) for _ in range(12)]

    words = []
    words.append(((npix - 1) & 0xF) | (((k - 1) & 7) << 4) | ((1 if relu else 0) << 8)
                 | ((1 if skip_rq else 0) << 9))
    words += [b & M32 for b in bias]
    words += [m & 0xFFFFFF for m in mult]
    words += [s & 0x3F for s in shift]
    # SRC window: word index = vec*4 + w, vec = pix*4 + blk, byte b of word w = channel 4w+b
    src_words = []
    for pix in range(8):
        for blk in range(4):
            for w in range(4):
                v = 0
                for b in range(4):
                    v |= (src[pix][blk][4 * w + b] & 0xFF) << (8 * b)
                src_words.append(v)
    words += src_words
    # WEIGHT window word index = blk*48 + pe*4 + w
    wgt_words = []
    for blk in range(4):
        for pe in range(12):
            for w in range(4):
                v = 0
                for b in range(4):
                    v |= (wgt[blk][pe][4 * w + b] & 0xFF) << (8 * b)
                wgt_words.append(v)
    words += wgt_words

    # ties: bias so that the last accumulation is an odd multiple of half -- applied by tweaking bias
    # after the fact is awkward; instead rely on random hits plus the directed 'ties' flavour below.
    exp = []
    for pix in range(8):
        if pix >= npix:
            exp += [0] * 32
            continue
        acc = []
        macerr = 0
        for pe in range(12):
            a = bias[pe]
            err = False
            for blk in range(k):
                dot = sum(src[pix][blk][i] * wgt[blk][pe][i] for i in range(16))
                t = a + dot
                if not (-(1 << 31) <= t < (1 << 31)):
                    err = True
                a = wrap32(t)
            acc.append(a)
            if err:
                macerr |= 1 << pe
        rq8 = [0] * 12
        sc = [0] * 12
        rqerr = 0
        scerr = 0
        if not skip_rq:
            for pe in range(12):
                if shift[pe] > 55:
                    rq8[pe] = 0
                    sc[pe] = 0
                    rqerr |= 1 << pe
                    scerr |= 1 << pe
                else:
                    rq8[pe] = ref.requant_s8(acc[pe], mult[pe], shift[pe], relu=bool(relu))
                    full = rne_full(acc[pe], mult[pe], shift[pe])
                    if -(1 << 31) <= full < (1 << 31):
                        sc[pe] = full
                    else:
                        sc[pe] = 0
                        scerr |= 1 << pe
        rq8_words = []
        for j in range(3):
            v = 0
            for b in range(4):
                v |= (rq8[4 * j + b] & 0xFF) << (8 * b)
            rq8_words.append(v)
        e = [a & M32 for a in acc] + rq8_words + [0] + [x & M32 for x in sc]
        e += [(rqerr << 16) | macerr, scerr, 0, 0]
        assert len(e) == 32
        exp += e
    words += exp
    assert len(words) == JOB_WORDS
    return words


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    rng = random.Random(0xE175)
    jobs = []
    # (npix, k, relu, skip_rq, mode)
    plan = [
        (8, 4, 0, 0, "rand"),
        (1, 1, 1, 0, "rand"),
        (5, 2, 0, 1, "rand"),
        (8, 4, 0, 0, "min"),
        (8, 4, 1, 0, "max"),
        (4, 4, 0, 0, "overflow"),
        (3, 3, 0, 0, "neg_overflow"),
        (8, 2, 0, 0, "shift0"),
        (8, 3, 1, 0, "shift55"),
        (6, 4, 0, 0, "shift56"),
        (8, 4, 0, 0, "mmax"),
        (8, 1, 0, 0, "ties"),
        (7, 4, 1, 0, "rand"),
        (2, 2, 0, 0, "rand"),
        (8, 4, 0, 0, "rand"),
        (1, 4, 0, 1, "min"),
    ]
    for (npix, k, relu, skip, mode) in plan:
        jobs.append(make_job(rng, npix, k, relu, skip, mode))
    with open(os.path.join(out, "vectors.hex"), "w") as f:
        for j in jobs:
            for w in j:
                f.write("%08x\n" % (w & M32))
    with open(os.path.join(out, "vectors.meta"), "w") as f:
        f.write("%d %d\n" % (len(jobs), JOB_WORDS))
    print("jobs=%d words_per_job=%d" % (len(jobs), JOB_WORDS))


if __name__ == "__main__":
    main()
