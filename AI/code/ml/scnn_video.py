"""Pinned original-video RAM decoding, with observed PTS and no semantic targets."""
from __future__ import annotations
from dataclasses import dataclass
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import stat
import subprocess
import sys
import time

from .scnn_source_resolver import (SourceResolver, FIELDS, TOKENS, digest,
                                  identity, integer, need, open_directory,
                                  read_pinned, relative)

MAX_VIDEO_BYTES = 32 * 1024**3
MAX_INDEX_BYTES = 128 * 1024**2
MAX_WINDOW_FRAMES = 4096
MAX_STDERR_BYTES = 65536
FFMPEG = os.environ.get('EITS_FFMPEG', '/opt/homebrew/bin/ffmpeg')


@dataclass(frozen=True)
class VideoFrameRGB:
    frame_index: int
    pts: int
    time_base: str
    pts_ns: int
    raw_digest: str
    rgb: bytes
    width: int
    height: int


def _json_pairs(pairs):
    result = {}
    for key, value in pairs:
        need(key not in result, 'Duplicate metadata key')
        result[key] = value
    return result


def _json(raw):
    return json.loads(raw, object_pairs_hook=_json_pairs,
                      parse_constant=lambda _: (_ for _ in ()).throw(ValueError('Nonfinite metadata')))


def _rational(value):
    need(type(value) is str and re.fullmatch(r'-?[0-9]+/[1-9][0-9]*', value),
         'Explicit rational required')
    return Fraction(value)


class PinnedVideoReader:
    """One hash pass per lifetime, one active window; callers exhaust or close.

    ffmpeg opens an inherited /dev/fd descriptor. Selection counts native decode
    frames from zero, so no input seek, copies, frame interpolation or nominal
    timestamp substitution occurs. pts_ns uses exact rational nearest/ties-even.
    Raw RGB is full native dimensions; cold/gap policy remains caller-declared.
    """
    def __init__(self, project, registry_pin, video_ref, pts_index_pin):
        self.fd = None
        self.active = None
        self.closed = False
        self.poisoned = False
        self.last_diagnostics = None
        self.resolver = SourceResolver(project, registry_pin)
        self.registry_snapshot = json.dumps(self.resolver.registry, sort_keys=True)
        self.ref = _json(json.dumps(video_ref))
        self.index_pin = _json(json.dumps(pts_index_pin))
        self.source, self.parts = self._validate_reference()
        self.source = _json(json.dumps(self.source))
        need(self.index_pin.get('source_video_sha256') == self.ref['sha256'],
             'PTS index source-video binding required')
        need(digest(self.index_pin.get('sha256')) and
             integer(self.index_pin.get('bytes'), 1, MAX_INDEX_BYTES), 'PTS index pin required')
        self.index_parts = relative(self.index_pin.get('path'))
        self.frames = self._read_index()
        self.bindings_snapshot = self._bindings()
        try:
            self._verify_metadata()
            self.fd = self._open_source()
            self._verify_source()
            sha, total = hashlib.sha256(), 0
            while True:
                chunk = os.read(self.fd, 1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                need(total <= self.ref['bytes'], 'Video exceeded pinned length')
                sha.update(chunk)
            need(total == self.ref['bytes'] and sha.hexdigest() == self.ref['sha256'],
                 'Video hash/length mismatch')
            os.lseek(self.fd, 0, os.SEEK_SET)
            self._verify_source()
            self._verify_metadata()
        except BaseException:
            self.close()
            raise

    def _validate_reference(self):
        r = self.ref
        need(type(r) is dict and type(r.get('source_id')) is str
             and r['source_id'] in self.resolver.registry['sources'] and 'path' not in r,
             'Registered unambiguous video required')
        parts = relative(r.get('relative_path'))
        n = r.get('native_identity')
        need(type(n) is dict and set(n) == set(FIELDS) and all(integer(n[k]) for k in FIELDS)
             and n['nlink'] == 1 and stat.S_ISREG(n['mode']), 'Complete video native identity required')
        need(digest(r.get('sha256')) and integer(r.get('bytes'), 1, MAX_VIDEO_BYTES)
             and n['size'] == r['bytes'] and integer(r.get('width'), 1, 8192)
             and integer(r.get('height'), 1, 8192)
             and r['width'] * r['height'] <= 67108864, 'Video bounds rejected')
        declared = self.resolver.registry['sources'][r['source_id']]
        # U04: open media under the resolver's effective root (same-native-identity
        # relocation of next_project), never the stale declared root.  Protection
        # is checked against BOTH the declared and the effective full path.
        effective_root = self.resolver.source_roots[r['source_id']]
        declared_full = str(Path(declared['root']).joinpath(*parts))
        full = str(Path(effective_root).joinpath(*parts))
        p = self.resolver.registry['protected']
        need(declared_full not in p['paths'] and full not in p['paths']
             and r['relative_path'] not in p['paths']
             and parts[-1].casefold() not in {v.casefold() for v in p['basenames']}
             and not any(v.casefold() in path.casefold() for path in (full, declared_full)
                         for v in (*TOKENS, *p['path_tokens']))
             and r['sha256'] not in p['sha256']
             and not any((v['dev'], v['ino']) == (n['dev'], n['ino']) for v in p['native_identities']),
             'Protected video declaration')
        return dict(declared, root=str(effective_root)), parts

    def _read_index(self):
        raw = read_pinned(self.resolver.project, self.index_parts, self.index_pin, MAX_INDEX_BYTES)
        rows = []
        tb = None
        raw_tb = None
        last = None
        for line in raw.splitlines():
            need(line, 'Empty PTS metadata line')
            r = _json(line)
            need(type(r) is dict and r.get('frame_index_zero_based_display_order') == len(rows)
                 and type(r.get('frame_index_zero_based_display_order')) is int,
                 'PTS frame order mismatch')
            need(r.get('stream_index') == 0 and type(r.get('stream_index')) is int,
                 'Only pinned first video stream supported')
            pts = r.get('source_pts_integer')
            need(type(pts) is int and (last is None or pts > last), 'PTS not strictly increasing')
            current_tb = _rational(r.get('source_time_base'))
            need(current_tb > 0 and (tb is None or tb == current_tb)
                 and (raw_tb is None or raw_tb == r['source_time_base']), 'PTS timebase drift')
            tb = current_tb
            raw_tb = r['source_time_base']
            actual = _rational(r.get('pts_seconds_rational'))
            need(actual == pts * tb, 'PTS rational mismatch')
            need(type(r.get('pts_ns_floor')) is int
                 and r['pts_ns_floor'] == (actual.numerator * 1000000000 // actual.denominator),
                 'PTS floor provenance mismatch')
            fields = r.get('raw_ffprobe_frame_fields')
            need(type(fields) is dict and fields.get('pts') == pts
                 and fields.get('stream_index') == 0, 'Raw ffprobe PTS mismatch')
            if last is not None:
                need(type(r.get('delta_pts_integer')) is int
                     and r['delta_pts_integer'] == pts - last, 'PTS delta provenance mismatch')
            rows.append((pts, raw_tb))
            last = pts
            need(len(rows) <= 1000000, 'PTS index frame bound exceeded')
        need(rows, 'Empty PTS index')
        return tuple(rows)

    def _bindings(self):
        return json.dumps({'ref': self.ref, 'index_pin': self.index_pin,
                           'source': self.source, 'parts': self.parts,
                           'index_parts': self.index_parts, 'frames': self.frames,
                           'registry_pin': self.resolver.pin,
                           'registry_parts': self.resolver.parts,
                           'project': str(self.resolver.project)}, sort_keys=True)

    def _verify_metadata(self):
        need(self._bindings() == self.bindings_snapshot, 'Video memory binding drift')
        need(json.dumps(self.resolver.registry, sort_keys=True) == self.registry_snapshot,
             'Registry memory drift')
        self.resolver.verify_registry()
        raw = read_pinned(self.resolver.project, self.index_parts, self.index_pin, MAX_INDEX_BYTES)
        # read_pinned validates the immutable SHA; no reparsing or media hash pass.
        need(len(raw) == self.index_pin['bytes'], 'Index drift')

    def _open_source(self):
        root = Path(self.source['root'])
        directory = open_directory(root)
        try:
            native = self.source['root_identity']
            st = os.fstat(directory)
            need((st.st_dev, st.st_ino) == (native['dev'], native['ino']), 'Video root drift')
            for part in self.parts[:-1]:
                nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
                os.close(directory)
                directory = nxt
            fd = os.open(self.parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                         dir_fd=directory)
            try:
                st = os.fstat(fd)
                # Actual-native protection is checked before any os.read/decoder.
                need(not any((v['dev'], v['ino']) == (st.st_dev, st.st_ino)
                             for v in self.resolver.registry['protected']['native_identities']),
                     'Protected actual video identity')
                need(stat.S_ISREG(st.st_mode) and st.st_nlink == 1
                     and identity(st) == self.ref['native_identity'], 'Video native mismatch')
                return fd
            except BaseException:
                os.close(fd)
                raise
        finally:
            os.close(directory)

    def _verify_source(self):
        need(self.fd is not None and identity(os.fstat(self.fd)) == self.ref['native_identity'],
             'Held video native drift')
        check = self._open_source()
        os.close(check)

    def iter_window(self, start_frame, stop_frame_exclusive):
        need(not self.poisoned, 'Reader poisoned: owned lifecycle UNKNOWN')
        need(not self.closed and self.active is None, 'Reader closed or window already active')
        need(integer(start_frame) and integer(stop_frame_exclusive)
             and 0 <= start_frame < stop_frame_exclusive <= len(self.frames)
             and stop_frame_exclusive - start_frame <= MAX_WINDOW_FRAMES, 'Invalid window bounds')
        window = _Window(self, start_frame, stop_frame_exclusive)
        self.active = window
        return window

    def close(self):
        if self.closed:
            return
        try:
            if self.active is not None:
                self.active.close()
        finally:
            if self.fd is not None:
                os.close(self.fd)
                self.fd = None
            self.closed = True

    def __enter__(self):
        need(not self.closed, 'Reader closed')
        return self

    def __exit__(self, *args):
        self.close()


class _Window:
    def __init__(self, reader, start, stop):
        self.reader, self.start, self.stop = reader, start, stop
        self.process = None
        self.generator = self._run()
        self.closed = False

    def __iter__(self):
        return self

    def __next__(self):
        if self.closed:
            raise StopIteration
        try:
            return next(self.generator)
        except StopIteration:
            self.closed = True
            if self.process is None:
                self.reader.active = None
            raise
        except BaseException:
            self.close()
            raise

    def close(self):
        if self.closed:
            return
        try:
            self.generator.close()
        finally:
            self.closed = True
            if self.process is None:
                self.reader.active = None

    def _run(self):
        r = self.reader
        selector = selectors.DefaultSelector()
        stdout, stderr_line, diagnostics = bytearray(), bytearray(), bytearray()
        metadata = []
        timebase = None
        stderr_total = 0
        count = 0
        completed = False
        child = None
        deadline = time.monotonic() + 180
        frame_size = r.ref['width'] * r.ref['height'] * 3
        argv = [FFMPEG, '-hide_banner', '-nostdin', '-loglevel', 'info',
                '-threads', '2', '-copyts', '-i', '/dev/fd/' + str(r.fd),
                '-map', '0:v:0', '-an', '-sn', '-dn', '-vf',
                'select=between(n\\,' + str(self.start) + '\\,' + str(self.stop - 1) + '),showinfo',
                '-fps_mode', 'passthrough', '-frames:v', str(self.stop - self.start),
                '-threads', '2', '-pix_fmt', 'rgb24', '-f', 'rawvideo', 'pipe:1']
        try:
            r._verify_metadata()
            r._verify_source()
            os.lseek(r.fd, 0, os.SEEK_SET)
            child = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     stdin=subprocess.DEVNULL, pass_fds=(r.fd,))
            self.process = child
            for pipe in (child.stdout, child.stderr):
                os.set_blocking(pipe.fileno(), False)
                selector.register(pipe, selectors.EVENT_READ)
            while selector.get_map() or stdout:
                need(count < self.stop - self.start or not stdout, 'Extra decoded RGB bytes')
                remaining = deadline - time.monotonic()
                need(remaining > 0, 'Video subprocess timeout')
                # Consume only one frame at a time, bounded by one RGB frame +64KiB.
                if len(stdout) >= frame_size and count < len(metadata):
                    pts = metadata[count]
                    expected_pts, expected_tb = r.frames[self.start + count]
                    need(pts == expected_pts and timebase == Fraction(expected_tb),
                         'Decoded frame PTS/timebase mismatch')
                    raw = bytes(stdout[:frame_size])
                    del stdout[:frame_size]
                    count += 1
                    need(count <= self.stop - self.start, 'Extra decoded frame')
                    r._verify_source()
                    yield VideoFrameRGB(self.start + count - 1, pts, expected_tb,
                                        round(Fraction(pts) * Fraction(expected_tb) * 1000000000),
                                        hashlib.sha256(raw).hexdigest(), raw,
                                        r.ref['width'], r.ref['height'])
                    continue
                if not selector.get_map():
                    need(not stdout, 'Truncated decode or missing frame metadata')
                    break
                for key, _ in selector.select(min(remaining, 0.25)):
                    pipe = key.fileobj
                    # Don't accumulate further stdout while a complete frame waits for timing.
                    if pipe is child.stdout and len(stdout) >= frame_size:
                        continue
                    chunk = os.read(pipe.fileno(), 65536)
                    if not chunk:
                        selector.unregister(pipe)
                        continue
                    if pipe is child.stdout:
                        stdout.extend(chunk)
                        need(len(stdout) <= frame_size + 65536, 'RGB buffer bound exceeded')
                    else:
                        stderr_total += len(chunk)
                        diagnostics.extend(chunk[:MAX_STDERR_BYTES - len(diagnostics)])
                        stderr_line.extend(chunk)
                        need(len(stderr_line) <= 131072, 'Decoder diagnostic line bound exceeded')
                        while b'\n' in stderr_line:
                            line, _, tail = stderr_line.partition(b'\n')
                            stderr_line = bytearray(tail)
                            text = line.decode('utf8', 'replace')
                            match = re.search(r'config in time_base:\s*([0-9]+/[0-9]+)', text)
                            if match:
                                current = Fraction(match.group(1))
                                need(timebase is None or timebase == current, 'Decoder timebase changed')
                                timebase = current
                            match = re.search(r'\bn:\s*([0-9]+)\s+pts:\s*(-?[0-9]+)', text)
                            if match and 'showinfo' in text:
                                need(int(match.group(1)) == len(metadata), 'Decoder frame order mismatch')
                                need(len(metadata) < self.stop - self.start, 'Extra decoder metadata')
                                dimensions = re.search(r'\bs:([0-9]+)x([0-9]+)\b', text)
                                need(dimensions is not None and
                                     (int(dimensions.group(1)), int(dimensions.group(2))) ==
                                     (r.ref['width'], r.ref['height']), 'Decoded dimensions mismatch')
                                metadata.append(int(match.group(2)))
            code = child.wait(timeout=max(0.001, deadline - time.monotonic()))
            need(code == 0, 'Decoder subprocess failed')
            need(count == self.stop - self.start and len(metadata) == count,
                 'Decoded frame count mismatch')
            r._verify_source()
            r._verify_metadata()
            completed = True
        finally:
            original = sys.exc_info()[1]
            cleanup_errors = []
            reaped = child is None
            try:
                selector.close()
                if child is not None:
                    if child.poll() is None:
                        child.terminate()
                        try:
                            child.wait(timeout=2)
                        except subprocess.TimeoutExpired:
                            child.kill()
                            child.wait(timeout=2)
                    reaped = child.returncode is not None
            except BaseException as exc:
                cleanup_errors.append(exc)
            finally:
                # Every pipe is closed independently, even when either wait fails.
                if child is not None:
                    for pipe in (child.stdout, child.stderr):
                        try:
                            pipe.close()
                        except BaseException as exc:
                            cleanup_errors.append(exc)
                self.process = None if reaped else child
                if not reaped:
                    r.poisoned = True
                r.last_diagnostics = {
                    'argv': argv, 'completed': completed and reaped and not cleanup_errors,
                    'decoded_frames': count, 'metadata_frames': len(metadata),
                    'stderr_bytes_observed': stderr_total,
                    'stderr_truncated': stderr_total > len(diagnostics),
                    'stderr': diagnostics.decode('utf8', 'replace'),
                    'exit_code': None if child is None else child.returncode,
                    'lifecycle': 'NOT_STARTED' if child is None else ('REAPED' if reaped else 'UNKNOWN'),
                    'cleanup_errors': [type(exc).__name__ + ': ' + str(exc)[:1024]
                                       for exc in cleanup_errors],
                    'owned_handle_retained': child is not None and not reaped,
                    'reader_poisoned': r.poisoned}
            # Guard errors and cleanup errors may not replace an original decode failure.
            try:
                if child is not None:
                    r._verify_source()
                    r._verify_metadata()
            except BaseException as exc:
                cleanup_errors.append(exc)
                r.last_diagnostics['guard_error'] = type(exc).__name__ + ': ' + str(exc)[:1024]
                r.last_diagnostics['completed'] = False
            if cleanup_errors:
                if original is not None and not isinstance(original, GeneratorExit):
                    original.add_note('Video cleanup/guard failure retained in last_diagnostics')
                elif not reaped:
                    raise RuntimeError('Video cleanup/guard failure; inspect retained diagnostics') from cleanup_errors[0]
                else:
                    raise cleanup_errors[0]
