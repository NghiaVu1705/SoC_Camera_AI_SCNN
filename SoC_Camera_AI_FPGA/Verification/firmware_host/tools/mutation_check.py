#!/usr/bin/env python3
"""mutation_check.py - do the host tests have teeth?

Takes a copy of src/eits_golden.c in the work directory, applies ONE deliberate
bug at a time (round-half-up instead of half-even, a wrong clamp, a missing
overflow flag, saturating instead of wrapping, a wrong stride, ...), rebuilds the
host checks and requires that each mutant is REJECTED:

  stage "vectors": tests/host_golden_check.c on the vector file of tools/gen_vectors.py
  stage "jobs"   : tests/host_jobs_dump.c  ->  tools/check_jobs.py (Python vs C)

The unmodified source must pass both stages (control). A surviving mutant means
the vectors / job table are too weak and the script exits 1. Nothing in the repo
is modified: mutants live in the work directory.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import os
import subprocess

SRC = "src/eits_golden.c"

# (name, stage, old text, new text) - each `old` must occur exactly once
MUTANTS = [
    ("rne: ties always round up (half-away)", "vectors",
     "(rem == half && (q & 1u) != 0u)", "(rem == half)"),
    ("rne: ties always round down", "vectors",
     "if (rem > half || (rem == half && (q & 1u) != 0u))", "if (rem > half)"),
    ("rne: rem >= half rounds up", "vectors",
     "if (rem > half || (rem == half && (q & 1u) != 0u))", "if (rem >= half)"),
    ("rne: tie parity inverted", "vectors",
     "(rem == half && (q & 1u) != 0u)", "(rem == half && (q & 1u) == 0u)"),
    ("rne: negative products not handled on the magnitude", "vectors",
     "uint64_t mag = neg ? ((uint64_t)0 - (uint64_t)product) : (uint64_t)product;",
     "uint64_t mag = (uint64_t)product; neg = 0;"),
    ("requant: shift 56 accepted", "vectors",
     "if (sh > EITS_SH_MAX) {", "if (sh > EITS_SH_MAX + 1u) {"),
    ("requant: shift > 55 does not set scaled32_error", "vectors",
     "o->rq_err = 1u;\n        o->s32_err = 1u;\n        return;", "o->rq_err = 1u;\n        return;"),
    ("requant: lower clamp -127", "vectors",
     "int64_t lo = relu ? 0 : -128;", "int64_t lo = relu ? 0 : -127;"),
    ("requant: ReLU lower bound 1", "vectors",
     "int64_t lo = relu ? 0 : -128;", "int64_t lo = relu ? 1 : -128;"),
    ("requant: upper clamp 126", "vectors",
     "((r > 127) ? 127 : r)", "((r > 127) ? 126 : r)"),
    ("requant: S32 fit excludes INT32_MIN", "vectors",
     "if (r >= (int64_t)INT32_MIN && r <= (int64_t)INT32_MAX)", "if (r > (int64_t)INT32_MIN && r <= (int64_t)INT32_MAX)"),
    ("requant: S32 fit excludes INT32_MAX", "vectors",
     "if (r >= (int64_t)INT32_MIN && r <= (int64_t)INT32_MAX)", "if (r >= (int64_t)INT32_MIN && r < (int64_t)INT32_MAX)"),
    ("acc: no underflow detection", "vectors",
     "if (t > (int64_t)INT32_MAX || t < (int64_t)INT32_MIN)", "if (t > (int64_t)INT32_MAX)"),
    ("acc: no overflow detection at +INT32_MAX exactly", "vectors",
     "if (t > (int64_t)INT32_MAX || t < (int64_t)INT32_MIN)", "if (t >= (int64_t)INT32_MAX || t < (int64_t)INT32_MIN)"),
    ("acc: overflow flag not sticky", "vectors",
     "err = 1u;                                         /* overflow, sticky */",
     "err = (b + 1u == k);"),
    ("acc: saturates instead of wrapping", "vectors",
     "acc = (int32_t)((uint32_t)acc + (uint32_t)d);",
     "acc = (t > (int64_t)INT32_MAX) ? INT32_MAX : ((t < (int64_t)INT32_MIN) ? INT32_MIN : (int32_t)t);"),
    ("dot16: activations treated as unsigned", "vectors",
     "s += (int32_t)a[i] * (int32_t)w[i];", "s += (int32_t)(uint8_t)a[i] * (int32_t)w[i];"),
    ("dot16: weights treated as unsigned", "vectors",
     "s += (int32_t)a[i] * (int32_t)w[i];", "s += (int32_t)a[i] * (int32_t)(uint8_t)w[i];"),
    ("golden_run: M truncated to 23 bits", "jobs",
     "job->rq_m[e] & EITS_M_MASK", "job->rq_m[e] & 0x7FFFFFu"),
    ("golden_run: rq_error flag at the wrong bit", "jobs",
     "q->flags_a |= 1u << (16u + e);", "q->flags_a |= 1u << (15u + e);"),
    ("golden_run: scaled32_error flag at the wrong bit", "jobs",
     "q->flags_b |= 1u << e;", "q->flags_b |= 1u << (e + 1u);"),
    ("golden_run: mac_error flag lost", "jobs",
     "if (merr)\n                q->flags_a |= 1u << e;", "if (merr && e == 99u)\n                q->flags_a |= 1u << e;"),
    ("golden_run: SKIP_RQ ignored", "jobs",
     "if (job->skip_rq)               /* SKIP_RQ: RQ8/SCALED32/FLAGS_B/rq_error read 0 */\n                continue;",
     ""),
    ("golden_run: wrong weight block stride", "jobs",
     "&job->wgt[0][e][0], EITS_N_PE * EITS_VEC_LEN,", "&job->wgt[0][e][0], EITS_VEC_LEN,"),
    ("golden_run: ReLU ignored", "jobs",
     "job->relu_all, &rq);", "0, &rq);"),
]


def build(cc, root, work, srcs, out, extra=()):
    cmd = [cc, "-std=c11", "-O1", "-DHOST_TEST", "-w", "-I" + os.path.join(root, "src"),
           "-I" + os.path.join(root, "bsp")] + list(extra) + srcs + ["-o", out]
    subprocess.run(cmd, check=True)


def stage_vectors(cc, root, work, golden_c, vectors):
    exe = os.path.join(work, "mut_golden_check")
    build(cc, root, work, [os.path.join(root, "tests", "host_golden_check.c"), golden_c], exe)
    r = subprocess.run([exe, vectors], stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    return r.returncode == 0


def stage_jobs(cc, root, work, golden_c):
    exe = os.path.join(work, "mut_jobs_dump")
    dump = os.path.join(work, "mut_jobs_dump.txt")
    build(cc, root, work, [os.path.join(root, "tests", "host_jobs_dump.c"),
                           os.path.join(root, "src", "eits_jobs.c"), golden_c], exe)
    with open(dump, "w") as f:
        subprocess.run([exe], check=True, stdout=f)
    r = subprocess.run([sys.executable, "-B", os.path.join(root, "tools", "check_jobs.py"), "--dump", dump],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    return r.returncode == 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--cc", default="cc")
    ap.add_argument("--vectors", required=True)
    args = ap.parse_args()

    work = os.path.join(args.workdir, "mut")
    os.makedirs(work, exist_ok=True)
    with open(os.path.join(args.root, SRC), encoding="utf-8") as f:
        original = f.read()
    golden_c = os.path.join(work, "eits_golden_mut.c")

    # control: the untouched source passes both stages
    with open(golden_c, "w", encoding="utf-8") as f:
        f.write(original)
    ctl = stage_vectors(args.cc, args.root, work, golden_c, args.vectors) and \
        stage_jobs(args.cc, args.root, work, golden_c)
    if not ctl:
        print("MUTATION: FAIL the unmodified golden model does not pass the host checks")
        return 1

    survivors = []
    for name, stage, old, new in MUTANTS:
        if original.count(old) != 1:
            print("MUTATION: FAIL mutant '%s': pattern occurs %d times in %s (update tools/mutation_check.py)"
                  % (name, original.count(old), SRC))
            return 1
        with open(golden_c, "w", encoding="utf-8") as f:
            f.write(original.replace(old, new))
        try:
            passed = stage_vectors(args.cc, args.root, work, golden_c, args.vectors) if stage == "vectors" \
                else stage_jobs(args.cc, args.root, work, golden_c)
        except subprocess.CalledProcessError:
            print("MUTATION: FAIL mutant '%s' does not compile" % name)
            return 1
        print("MUTATION: %-9s %s [%s]" % ("SURVIVED" if passed else "killed", name, stage))
        if passed:
            survivors.append(name)

    ok = not survivors
    print("MUTATION: %s (%d mutants, %d killed, %d survived)"
          % ("PASS" if ok else "FAIL", len(MUTANTS), len(MUTANTS) - len(survivors), len(survivors)))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
