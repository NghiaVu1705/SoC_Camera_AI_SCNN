"""Write LEDGER.json: source, licence, retrieval date and SHA-256 of every downloaded public archive (run with python3 -I)."""
import hashlib, json, os, sys, datetime

ROOT = "/Users/m1/Documents/EITS-public-datasets"
ENTRIES = [
    {"name": "DhakaAI", "licence": "CC0-1.0", "licence_url": "http://creativecommons.org/publicdomain/zero/1.0",
     "source": "https://doi.org/10.7910/DVN/POREXF (Harvard Dataverse files 4080444 train.rar, 4080443 test1.rar)",
     "files": ["dhakaai/train.rar", "dhakaai/test1.rar"], "use": "coarse vehicles (publisher-exhaustive)"},
    {"name": "HELMET (Myanmar), Siebert & Lin 2020", "licence": "CC-BY-4.0",
     "licence_url": "https://creativecommons.org/licenses/by/4.0/", "attribution": "Siebert F.W., Lin H., Accident Analysis and Prevention 134 (2020); OSF 4pwj8",
     "source": "https://osf.io/4pwj8/ (OSF API node licence: CC-By Attribution 4.0 International)",
     "files": ["helmet_myanmar_osf/Readme.txt", "helmet_myanmar_osf/annotation.zip", "helmet_myanmar_osf/data_split.csv",
               "helmet_myanmar_osf/part_7.zip"], "use": "coarse motorcycles (partial coverage), cold single frames"},
    {"name": "CCPD (CCPD2020 / CCPD-Green)", "licence": "MIT", "licence_url": "https://github.com/detectRecog/CCPD",
     "attribution": "Xu Z. et al., ECCV 2018, 'Towards End-to-End License Plate Detection and Recognition'",
     "source": "https://github.com/detectRecog/CCPD (README: 'This dataset is open-source under MIT license.')",
     "files": ["ccpd/CCPD2020.download"], "use": "plate corners; OCR pretraining (province character dropped, W plates excluded)"},
    {"name": "alirahman08/motorcycle-detection-dataset (Hugging Face, re-upload of Roboflow projects)",
     "licence": "helmet/: CC-BY-4.0; helmet_license_plate/: MIT (per folder data.yaml / README.dataset.txt)",
     "source": "https://huggingface.co/datasets/alirahman08/motorcycle-detection-dataset@1dc75fff4caed4b2f5fec551fa6fc1c0dc88a977",
     "attribution": "Roboflow Universe projects innovatech/motorcycle-helmet-q0wmd (CC BY 4.0) and "
                    "object-detection-helmetslicense/motorcycle-helmet-and-license-plate-detection (MIT)",
     "files": [], "per_file_sha256": "recorded per image in _built/*/records.jsonl",
     "use": "helmet crops; rider/head boxes for the coarse rider head"},
    {"name": "COCO 2017 (train2017 subset with vehicles)",
     "licence": "annotations CC-BY-4.0 (COCO Consortium); images: each under its Flickr licence, recorded per record "
                "in _built/public_all_v2/records.jsonl (COCO terms of use: images used per the Flickr terms)",
     "licence_url": "https://cocodataset.org/#termsofuse",
     "attribution": "Lin T.-Y. et al., 'Microsoft COCO: Common Objects in Context', ECCV 2014",
     "source": "http://images.cocodataset.org/annotations/annotations_trainval2017.zip (S3 ETag/MD5 "
               "f4bbac642086de4f52a3fdda2de5fa2c verified) and http://images.cocodataset.org/train2017/<id>.jpg",
     "files": ["coco2017/annotations_trainval2017.zip"],
     "per_file_sha256": "15,141 images of train2017 (motorcycle/bicycle or >= 2 cars/buses/trucks); SHA-256 per image "
                        "in _built/public_all_v2/records.jsonl",
     "use": "coarse vehicles (exhaustive; two-wheelers merged with riders), riders and heads derived from persons and "
            "face keypoints"},
    {"name": "CCPD2019 (blue plates; original archive via a Hugging Face mirror)", "licence": "MIT",
     "licence_url": "https://github.com/detectRecog/CCPD",
     "attribution": "Xu Z. et al., ECCV 2018, 'Towards End-to-End License Plate Detection and Recognition'",
     "source": "https://huggingface.co/datasets/htkien95/ccpd2019 (CCPD2019.tar.xz; the publisher's Google Drive link "
               "refused with 'quota exceeded'); the archive's own LICENSE file: MIT, Copyright (c) 2017 CCPD",
     "files": ["ccpd2019/CCPD2019.tar.xz"],
     "use": "OCR training of the alphanumeric part (province glyph cropped at 14 % of the rectified plate, measured on the "
            "column edge profile of 300 ccpd_base and 300 ccpd_db plates); plate corners; capped per folder"},
    {"name": "MIO-TCD localization (2017)", "licence": "CC-BY-NC-SA-4.0 (README.txt of the archive; non-commercial)",
     "licence_url": "http://creativecommons.org/licenses/by-nc-sa/4.0/",
     "attribution": "Luo Z. et al., 'MIO-TCD: A new benchmark dataset for vehicle classification and localization', "
                    "IEEE TIP 2018",
     "source": "https://tcd.miovision.com/static/dataset/MIO-TCD-Localization.tar (no account)",
     "files": ["miotcd/MIO-TCD-Localization.tar"],
     "use": "downloaded for coarse vehicles from fixed traffic cameras (builder build_miotcd.py); not in public_all_v4"},
    {"name": "VNTraffic vehicle tracking (Vietnam, 1920x1080, 30 fps, 17 s)", "licence": "CC-BY-4.0",
     "licence_url": "https://creativecommons.org/licenses/by/4.0/",
     "source": "https://zenodo.org/records/18195750 (Vehicle_Tracking.zip, md5 a1a511436e55b8168928a6a278ae2ba7)",
     "files": ["vn_vehicle_tracking/Vehicle_Tracking.zip"],
     "use": "held-out tracking benchmark only (MOT ground truth, no classes); never trained on"},
    {"name": "shravya11/bike-helmet-dataset (Hugging Face; annotated parts train/valid/test and helmet_voc only)",
     "licence": "CC-BY-4.0 (repo card); the Roboflow README.dataset.txt of the COCO part says 'License: Public Domain'",
     "source": "https://huggingface.co/datasets/shravya11/bike-helmet-dataset@a0b9f0348d2d4d93d1022783adfd4c74200a2fa5 "
               "(2,910 files fetched one by one; the unannotated web-image folders, licence unknown, were not fetched)",
     "files": ["shravya11_bike_helmet/README.dataset.txt", "shravya11_bike_helmet/README.roboflow.txt"],
     "per_file_sha256": "recorded per image in _built/public_all_v5+/records.jsonl",
     "use": "helmet crops after the leakage guard against alirahman08 (1,600 of 2,140 images dropped as copies)"},
    {"name": "DeBoniz/helmet-detection-dataset (Hugging Face)", "licence": "CC-BY-4.0 (repo card)",
     "source": "https://huggingface.co/datasets/DeBoniz/helmet-detection-dataset@a14955d41c4209935d2bee70a2e7224a8fdc0f4a",
     "files": ["deboniz_helmet/helmet-detection-dataset.zip"],
     "use": "helmet crops after the leakage guard against alirahman08 (groups within 11 dHash bits dropped)"},
]


def sha(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 22), b""):
            digest.update(chunk)
    return digest.hexdigest()


ledger = {"schema": "EITS_PUBLIC_LEDGER_1", "written_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
          "rights_status": "DECLARED_BY_PUBLISHER_NOT_LEGALLY_VERIFIED", "entries": []}
for entry in ENTRIES:
    files = []
    for rel in entry["files"]:
        path = os.path.join(ROOT, rel)
        if os.path.exists(path):
            files.append({"path": rel, "bytes": os.path.getsize(path), "sha256": sha(path),
                          "mtime_utc": datetime.datetime.fromtimestamp(os.path.getmtime(path), datetime.timezone.utc).isoformat(timespec="seconds")})
        else:
            files.append({"path": rel, "missing": True})
    ledger["entries"].append(dict(entry, files=files))
json.dump(ledger, open(os.path.join(ROOT, "LEDGER.json"), "w"), indent=1)
print(json.dumps([{e["name"]: [(f["path"], f.get("sha256", "missing")[:16]) for f in e["files"]]} for e in ledger["entries"]], indent=1))
