"""Open the training gate of configs/model_training.json for ONE public-round run (the caller restores it with git checkout).

Edits exactly: training_authorized true, the two approved manifest paths/pins (bound to the data of this run) and the
three step caps. Learning rate and other hyper-parameters are passed to the trainer, not written here.
    gate_public.py probe|open <max_steps> <split_pin> <records_pin> <label>
    gate_public.py state
"""
import hashlib, json, subprocess, sys

REPO = '/Users/m1/Documents/EyeInTheSky_Next'
CFG = REPO + '/configs/model_training.json'
CLOSED_PREFIX = '4d54095ceedd7de9362af0c8'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def build(closed, max_steps, split_pin, records_pin, label):
    t = closed.decode('ascii')
    for pin in (split_pin, records_pin):
        assert len(pin) == 64 and all(c in '0123456789abcdef' for c in pin), pin
    edits = [
        ('    "approved_split_manifest_path": null,\n', '    "approved_split_manifest_path": "public:%s/splits",\n' % label),
        ('    "approved_split_manifest_sha256": null,\n', '    "approved_split_manifest_sha256": "%s",\n' % split_pin),
        ('    "approved_annotation_manifest_path": null,\n', '    "approved_annotation_manifest_path": "public:%s/records",\n' % label),
        ('    "approved_annotation_manifest_sha256": null,\n', '    "approved_annotation_manifest_sha256": "%s",\n' % records_pin),
        ('    "training_authorized": false,\n', '    "training_authorized": true,\n'),
        ('    "epochs_max": 3,\n', '    "epochs_max": 100000,\n'),
        ('    "optimizer_steps_per_task_max": 192,\n', '    "optimizer_steps_per_task_max": %d,\n' % max_steps),
        ('    "steps_per_epoch_max": 64,\n', '    "steps_per_epoch_max": 100000,\n'),
    ]
    for old, new in edits:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    data = t.encode('ascii')
    doc = json.loads(data)
    assert doc['approval_gates']['training_authorized'] is True
    assert doc['pilot']['optimizer_steps_per_task_max'] == max_steps
    return data


def main():
    mode = sys.argv[1]
    closed = subprocess.check_output(['git', '-C', REPO, 'show', 'HEAD:configs/model_training.json'])
    assert sha(closed).startswith(CLOSED_PREFIX), 'HEAD config is not the closed one'
    if mode == 'state':
        data = open(CFG, 'rb').read()
        closed_now = sha(data).startswith(CLOSED_PREFIX)
        print('config sha256', sha(data)[:24], 'closed:', closed_now)
        raise SystemExit(0 if closed_now else 1)
    max_steps, split_pin, records_pin, label = int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
    data = build(closed, max_steps, split_pin, records_pin, label)
    if mode == 'probe':
        print('probe only: open config sha256', sha(data)[:16], 'max_steps', max_steps)
        return
    if mode == 'open':
        assert sha(open(CFG, 'rb').read()).startswith(CLOSED_PREFIX), 'config is not closed before opening'
        open(CFG, 'wb').write(data)
        print('gate opened: config sha256', sha(data)[:16], 'max_steps', max_steps, 'label', label)
        return
    raise SystemExit('unknown mode')


main()
