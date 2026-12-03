"""fwdump_to_vectors.py - convert the firmware self-test job table (tests/host_jobs_dump.c output) into the
vectors.hex layout of tb_engine_top (613 words per job), so the RTL is simulated against exactly the jobs
and the exact C-golden results that the firmware will use on the board.
Usage: python3 -B fwdump_to_vectors.py JOBS_DUMP.txt OUTDIR   (writes OUTDIR/vectors_fw.hex and prints the job count)
"""
import sys, os

M32 = 0xFFFFFFFF
JW = 1 + 12 + 12 + 12 + 128 + 192 + 256


def b8(x):
    return x & 0xFF


def main():
    jobs, cur = [], None
    for ln in open(sys.argv[1]):
        t = ln.split()
        if not t or t[0].startswith("#"):
            continue
        if t[0] == "JOB":
            cur = {"n": int(t[3]), "k": int(t[4]), "relu": int(t[5]), "skip": int(t[6]),
                   "src": {}, "wgt": {}, "exp": {}}
            jobs.append(cur)
        elif t[0] == "BIAS":
            cur["bias"] = [int(x) for x in t[1:13]]
        elif t[0] == "M":
            cur["m"] = [int(x) for x in t[1:13]]
        elif t[0] == "SH":
            cur["sh"] = [int(x) for x in t[1:13]]
        elif t[0] == "SRC":
            cur["src"][(int(t[1]), int(t[2]))] = [int(x) for x in t[3:19]]
        elif t[0] == "WGT":
            cur["wgt"][(int(t[1]), int(t[2]))] = [int(x) for x in t[3:19]]
        elif t[0] == "EXP":
            cur["exp"][int(t[1])] = [int(x) for x in t[2:]]
    words = []
    for j in jobs:
        w = [(j["n"] - 1) | ((j["k"] - 1) << 4) | (j["relu"] << 8) | (j["skip"] << 9)]
        w += [x & M32 for x in j["bias"]] + [x & M32 for x in j["m"]] + [x & 0x3F for x in j["sh"]]
        for pix in range(8):
            for blk in range(4):
                v = j["src"].get((pix, blk), [0] * 16)
                for ww in range(4):
                    w.append(sum(b8(v[4 * ww + b]) << (8 * b) for b in range(4)))
        for blk in range(4):
            for pe in range(12):
                v = j["wgt"].get((blk, pe), [0] * 16)
                for ww in range(4):
                    w.append(sum(b8(v[4 * ww + b]) << (8 * b) for b in range(4)))
        for pix in range(8):
            e = j["exp"].get(pix)
            if e is None:
                w += [0] * 32
                continue
            acc, rq8, sc, fa, fb = e[0:12], e[12:24], e[24:36], e[36], e[37]
            w += [a & M32 for a in acc]
            for jj in range(3):
                w.append(sum(b8(rq8[4 * jj + b]) << (8 * b) for b in range(4)))
            w.append(0)
            w += [s & M32 for s in sc]
            w += [fa & M32, fb & M32, 0, 0]
        assert len(w) == JW, len(w)
        words += w
    out = os.path.join(sys.argv[2], "vectors_fw.hex")
    os.makedirs(sys.argv[2], exist_ok=True)
    with open(out, "w") as f:
        for x in words:
            f.write("%08x\n" % (x & M32))
    print("jobs=%d" % len(jobs))


if __name__ == "__main__":
    main()
