"""Read-only pinned source I/O for dataset declarations; no semantic processing."""
from __future__ import annotations
import hashlib
import json
import os
from pathlib import Path
import stat

MAX_BYTES = 64 * 1024 * 1024
FIELDS = ('dev', 'ino', 'size', 'mtime_ns', 'ctime_ns', 'nlink', 'mode')
EXTERNAL_ROOTS = tuple(Path(p) for p in (
    '/Users/m1/Documents/1/ICDC/EyeInTheSky/Data',
    '/Users/m1/Documents/1/AI_train', '/Users/m1/Documents/Build_something_good'))
TOKENS = ('gold_holdout', 'test_new_site', 'sealed', 'img_4150')


def need(condition, message):
    if not condition:
        raise ValueError(message)


def integer(value, low=0, high=(1 << 63) - 1):
    return type(value) is int and low <= value <= high


def digest(value):
    return type(value) is str and len(value) == 64 and all(c in '0123456789abcdef' for c in value)


def relative(value):
    need(type(value) is str and value and '\\' not in value and '\x00' not in value,
         'Canonical relative POSIX path required')
    parts = value.split('/')
    need(all(p and p not in ('.', '..') for p in parts), 'Unsafe relative path')
    return parts


def identity(info):
    return dict(zip(FIELDS, (info.st_dev, info.st_ino, info.st_size,
                            info.st_mtime_ns, info.st_ctime_ns, info.st_nlink, info.st_mode)))


def open_directory(path):
    """Walk absolute ancestors using directory descriptors, never following links."""
    need(path.is_absolute() and str(path) == os.path.normpath(str(path)), 'Canonical absolute root required')
    fd = os.open('/', os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in path.parts[1:]:
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
        return fd
    except BaseException:
        os.close(fd)
        raise


def read_pinned(root, parts, pin, cap, root_identity=None, protected_native=()):
    fds = []
    try:
        fd = open_directory(root)
        fds.append(fd)
        root_stat = os.fstat(fd)
        if root_identity is not None:
            need((root_stat.st_dev, root_stat.st_ino) == (root_identity['dev'], root_identity['ino']), 'Source root identity mismatch')
        for part in parts[:-1]:
            fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            fds.append(fd)
        media = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        fds.append(media)
        before = os.fstat(media)
        need(stat.S_ISREG(before.st_mode) and before.st_nlink == 1, 'Independent regular file required')
        need(not any((v['dev'], v['ino']) == (before.st_dev, before.st_ino) for v in protected_native),
             'Protected actual native identity')
        need(0 < before.st_size <= cap and before.st_size == pin['bytes'], 'Source byte count mismatch')
        if 'native_identity' in pin:
            need(identity(before) == pin['native_identity'], 'Source native identity mismatch')
        chunks, total, sha = [], 0, hashlib.sha256()
        while True:
            chunk = os.read(media, min(1024 * 1024, cap + 1 - total))
            if not chunk:
                break
            total += len(chunk)
            need(total <= cap and total <= pin['bytes'], 'Source exceeds declared bounds')
            sha.update(chunk)
            chunks.append(chunk)
        need(identity(os.fstat(media)) == identity(before), 'Source modified during read')
        need(total == pin['bytes'] and sha.hexdigest() == pin['sha256'], 'Source hash/length mismatch')
        # Re-walk the live pathname: the original directory fd alone cannot detect a moved ancestor.
        check = open_directory(root)
        try:
            need((os.fstat(check).st_dev, os.fstat(check).st_ino) == (root_stat.st_dev, root_stat.st_ino), 'Root replaced during read')
            for part in parts[:-1]:
                nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=check)
                os.close(check)
                check = nxt
            need(identity(os.stat(parts[-1], dir_fd=check, follow_symlinks=False)) == identity(before), 'Source path replaced during read')
        finally:
            os.close(check)
        return b''.join(chunks)
    except OSError as exc:
        raise ValueError('Source I/O rejected: ' + str(exc)) from exc
    finally:
        for fd in reversed(fds):
            os.close(fd)


class SourceResolver:
    def __init__(self, project, registry_pin):
        self.project = Path(project).absolute()
        need(type(registry_pin) is dict and digest(registry_pin.get('sha256'))
             and integer(registry_pin.get('bytes'), 1, 16 * 1024 * 1024), 'Registry pin required')
        self.pin = dict(registry_pin)
        self.parts = relative(self.pin.get('path'))
        raw = self.verify_registry()
        def pairs(items):
            result = {}
            for key, value in items:
                need(key not in result, 'Duplicate registry JSON key')
                result[key] = value
            return result
        self.registry = json.loads(raw, object_pairs_hook=pairs,
                                   parse_constant=lambda _: (_ for _ in ()).throw(ValueError('Nonfinite registry value')))
        r = self.registry
        need(type(r) is dict and r.get('schema') == 'EITS_SCNN_SOURCE_REGISTRY_1', 'Registry schema mismatch')
        need(type(r.get('sources')) is dict and r['sources'], 'Missing source registry')
        need(bool(r.get('protection_refs')), 'Missing protection provenance')
        p = r.get('protected')
        need(type(p) is dict and all(type(p.get(k)) is list for k in ('paths', 'basenames', 'sha256', 'native_identities', 'path_tokens')), 'Protection declaration required')
        need(all(type(v) is str and v for k in ('paths', 'basenames', 'path_tokens') for v in p[k]), 'Invalid protected path declaration')
        need(all(digest(v) for v in p['sha256']), 'Invalid protected hash')
        need(all(type(v) is dict and integer(v.get('dev')) and integer(v.get('ino')) for v in p['native_identities']), 'Invalid protected identity')
        self.source_roots = {}
        for name, source in r['sources'].items():
            need(type(name) is str and name and type(source) is dict, 'Invalid source declaration')
            need(source.get('access') == 'read_only' and type(source.get('provenance')) is str and source['provenance'].strip(), 'Read-only source provenance required')
            need(source.get('disposition', 'admitted') == 'admitted' and source.get('status', 'admitted') == 'admitted' and source.get('protected', False) is False, 'Held source declaration')
            need(type(source.get('root')) is str, 'Source root required')
            root = Path(source['root'])
            need(root.is_absolute() and str(root) == source['root'] and str(root) == os.path.normpath(str(root)), 'Canonical absolute root required')
            native = source.get('root_identity')
            need(type(native) is dict and integer(native.get('dev')) and integer(native.get('ino')), 'Root identity required')
            root = self._source_root(name, source)
            self.source_roots[name] = root
            try:
                fd = open_directory(root)
                try:
                    info = os.fstat(fd)
                    need((info.st_dev, info.st_ino) == (native['dev'], native['ino']), 'Root identity mismatch')
                finally:
                    os.close(fd)
            except OSError as exc:
                raise ValueError('Invalid source root') from exc

    def _source_root(self, name, source):
        """Resolve only a renamed project directory by its pinned native identity.

        Never edit the registry, follow a symlink, relocate external roots, or
        replace media pins. A reoccupied historical path is ambiguous and HOLDs.
        """
        declared = Path(source['root'])
        if declared.is_relative_to(self.project) or declared in EXTERNAL_ROOTS:
            return declared
        need(name == 'next_project' and not os.path.lexists(declared),
             'Source root outside allowlist or historical path occupied')
        try:
            fd = open_directory(self.project)
            try:
                info = os.fstat(fd)
                native = source['root_identity']
                need((info.st_dev, info.st_ino) == (native['dev'], native['ino']),
                     'Relocated project root identity mismatch')
            finally:
                os.close(fd)
        except OSError as exc:
            raise ValueError('Invalid relocated project root') from exc
        return self.project

    def verify_registry(self):
        raw = read_pinned(self.project, self.parts, self.pin, 16 * 1024 * 1024)
        if hasattr(self, 'registry'):
            for name, source in self.registry['sources'].items():
                try:
                    root = self._source_root(name, source)
                    need(root == self.source_roots[name], 'Source root binding changed')
                    fd = open_directory(root)
                    try:
                        info = os.fstat(fd)
                        native = source['root_identity']
                        need((info.st_dev, info.st_ino) == (native['dev'], native['ino']), 'Root identity changed')
                    finally:
                        os.close(fd)
                except OSError as exc:
                    raise ValueError('Source root verification rejected') from exc
        return raw

    def validate_reference(self, ref):
        need(type(ref) is dict and type(ref.get('source_id')) is str and ref.get('source_id') in self.registry['sources'] and 'path' not in ref, 'Registered unambiguous source reference required')
        parts = relative(ref.get('relative_path'))
        native = ref.get('native_identity')
        need(type(native) is dict and set(native) == set(FIELDS)
             and all(integer(native[k]) for k in FIELDS) and native['nlink'] == 1
             and stat.S_ISREG(native['mode']), 'Complete native identity required')
        need(digest(ref.get('sha256')) and integer(ref.get('bytes'), 1, MAX_BYTES)
             and native['size'] == ref['bytes'] and integer(ref.get('width'), 1, 8192)
             and integer(ref.get('height'), 1, 8192) and ref['width'] * ref['height'] <= MAX_BYTES, 'Invalid image declaration')
        source = self.registry['sources'][ref['source_id']]
        declared_full = str(Path(source['root']).joinpath(*parts))
        full = str(self.source_roots[ref['source_id']].joinpath(*parts))
        p = self.registry['protected']
        need(declared_full not in p['paths'] and full not in p['paths'] and ref['relative_path'] not in p['paths']
             and parts[-1].casefold() not in {v.casefold() for v in p['basenames']}
             and not any(v.casefold() in path.casefold() for path in (full, declared_full)
                        for v in (*TOKENS, *p['path_tokens']))
             and ref['sha256'] not in p['sha256']
             and not any((v['dev'], v['ino']) == (native['dev'], native['ino']) for v in p['native_identities']), 'Protected source declaration')
        return dict(source, root=str(self.source_roots[ref['source_id']])), parts

    def validate_legacy_reference(self, ref):
        """Check protected declarations without opening legacy media or requiring native pins."""
        need(type(ref) is dict and 'source_id' not in ref and digest(ref.get('sha256')),
             'Unambiguous legacy image declaration required')
        parts = relative(ref.get('path'))
        full = str(self.project.joinpath(*parts))
        historical = [str(Path(source['root']).joinpath(*parts))
                      for name, source in self.registry['sources'].items()
                      if self.source_roots[name] == self.project]
        p = self.registry['protected']
        native = ref.get('native_identity')
        if native is not None:
            need(type(native) is dict and integer(native.get('dev')) and integer(native.get('ino')),
                 'Invalid legacy native identity')
        need(not any(path in p['paths'] for path in (full, *historical)) and ref['path'] not in p['paths']
             and parts[-1].casefold() not in {v.casefold() for v in p['basenames']}
             and not any(v.casefold() in path.casefold() for path in (full, *historical)
                        for v in (*TOKENS, *p['path_tokens']))
             and ref['sha256'] not in p['sha256']
             and (native is None or not any((v['dev'], v['ino']) == (native['dev'], native['ino'])
                                           for v in p['native_identities'])), 'Protected legacy declaration')

    def read_legacy_image(self, ref, max_bytes):
        """Read legacy media with registry protection against actual fd identity."""
        self.validate_legacy_reference(ref)
        need(integer(max_bytes, 1, MAX_BYTES) and integer(ref.get('bytes'), 1, max_bytes),
             'Invalid legacy image read bound')
        self.verify_registry()
        raw = read_pinned(self.project, relative(ref['path']), ref, max_bytes,
                          protected_native=self.registry['protected']['native_identities'])
        self.verify_registry()
        return raw

    def read_image(self, ref, max_bytes):
        source, parts = self.validate_reference(ref)
        need(integer(max_bytes, 1, MAX_BYTES) and ref['bytes'] <= max_bytes, 'Invalid image read bound')
        self.verify_registry()
        raw = read_pinned(Path(source['root']), parts, ref, max_bytes, source['root_identity'],
                          self.registry['protected']['native_identities'])
        self.verify_registry()
        return raw
