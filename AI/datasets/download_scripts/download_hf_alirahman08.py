"""Tải hai thư mục helmet/ và helmet_license_plate/ của HF alirahman08/motorcycle-detection-dataset tại một commit cố định."""
import concurrent.futures as cf, json, os, sys, time, urllib.request
SHA = '1dc75fff4caed4b2f5fec551fa6fc1c0dc88a977'
BASE = 'https://huggingface.co/datasets/alirahman08/motorcycle-detection-dataset/resolve/' + SHA + '/'
listing, out = sys.argv[1], sys.argv[2]
files = [s['rfilename'] for s in json.load(open(listing))['siblings'] if s['rfilename'].split('/')[0] in ('helmet', 'helmet_license_plate')]
def fetch(rel):
    dst = os.path.join(out, rel)
    if os.path.exists(dst) and os.path.getsize(dst) > 0:
        return 0
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    for attempt in range(5):
        try:
            with urllib.request.urlopen(BASE + urllib.request.quote(rel), timeout=60) as r, open(dst + '.part', 'wb') as f:
                f.write(r.read())
            os.replace(dst + '.part', dst)
            return 1
        except Exception as e:
            time.sleep(2 + attempt * 3)
    print('FAILED', rel, flush=True)
    return -1
t0 = time.time(); done = 0; fail = 0
with cf.ThreadPoolExecutor(8) as ex:
    for i, r in enumerate(ex.map(fetch, files), 1):
        fail += r < 0
        if i % 500 == 0:
            print(f'{i}/{len(files)} files, {time.time()-t0:.0f}s, failed {fail}', flush=True)
print(f'DONE {len(files)} files, failed {fail}, {time.time()-t0:.0f}s', flush=True)
