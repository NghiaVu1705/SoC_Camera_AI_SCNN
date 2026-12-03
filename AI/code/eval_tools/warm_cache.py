"""Pre-render the coarse letterbox cache of a built directory with several processes (no training, no gate)."""
import sys
from concurrent.futures import ProcessPoolExecutor

BUILT, CACHE = sys.argv[1], sys.argv[2]


def work(args):
    role, start, step = args
    from software.public_data.dataset import PublicDataset
    data = PublicDataset(BUILT, "perception_coarse", role, cache_dir=CACHE)
    for i in range(start, len(data), step):
        data._coarse_pixels(data.records[i]["image"])
    return role, len(range(start, len(data), step))


if __name__ == "__main__":
    jobs = [(role, k, 8) for role in ("internal_train", "internal_validation", "public_test") for k in range(8)]
    with ProcessPoolExecutor(8) as pool:
        done = list(pool.map(work, jobs))
    print({role: sum(n for r, n in done if r == role) for role in ("internal_train", "internal_validation", "public_test")})
