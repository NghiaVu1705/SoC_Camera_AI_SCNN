"""Encode every record of a built dir for the given tasks and roles; report failures (no training)."""
import sys, json
from concurrent.futures import ProcessPoolExecutor
from software.public_data.dataset import PublicDataset

def work(args):
    built, task, role, start, stop = args
    ds = PublicDataset(built, task, role)
    bad = []
    for i in range(start, min(stop, len(ds))):
        try:
            ds[i]
        except Exception as e:  # noqa
            bad.append((ds.records[i]["sample_id"], type(e).__name__, str(e)[:80]))
    return task, role, min(stop, len(ds)) - start, bad

if __name__ == "__main__":
    built, tasks = sys.argv[1], sys.argv[2].split(",")
    jobs = []
    for task in tasks:
        for role in ("internal_train", "internal_validation", "public_test"):
            try:
                n = len(PublicDataset(built, task, role))
            except ValueError:
                continue
            jobs += [(built, task, role, s, s + 500) for s in range(0, n, 500)]
    totals = {}
    with ProcessPoolExecutor(8) as pool:
        for task, role, n, bad in pool.map(work, jobs):
            t = totals.setdefault(f"{task}|{role}", {"n": 0, "bad": []})
            t["n"] += n; t["bad"] += bad
    print(json.dumps({k: {"n": v["n"], "bad": len(v["bad"]), "examples": v["bad"][:3]} for k, v in totals.items()}, indent=1))
