#!/usr/bin/env python3
"""Build and verify a source-only candidate; never commit, tag or upload."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PREFIX = 'quietshot-next'


def payload(root):
    names = (root / 'release-files.txt').read_text().splitlines()
    if len(names) != len(set(names)) or not names:
        raise ValueError('unique explicit source manifest required')
    files = {}
    for name in names:
        relative = PurePosixPath(name)
        if relative.is_absolute() or any(p in ('', '.', '..') for p in name.split('/')):
            raise ValueError('noncanonical manifest path')
        path = root
        for part in relative.parts:
            path /= part
            if path.is_symlink():
                raise ValueError('source symlink refused: ' + name)
        info = path.stat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError('single regular source file required: ' + name)
        data = path.read_bytes()
        if re.search(rb'/(?:Users|home)/[A-Za-z0-9._-]+/', data) or re.search(rb'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----', data):
            raise ValueError('private path or key marker in: ' + name)
        mode = 0o755 if info.st_mode & 0o111 else 0o644
        files[name] = (data, mode)
    if (root / '.git').exists():
        listed = subprocess.check_output(['git', '-C', str(root), 'ls-files', '--cached', '--others', '--exclude-standard', '-z'])
        visible = {p.decode() for p in listed.split(b'\0') if p}
        if visible != set(files):
            raise ValueError('Git-visible files differ from explicit payload: ' + repr(sorted(visible ^ set(files))))
    return files


def archive_bytes(path, files):
    with zipfile.ZipFile(path, 'x', compression=zipfile.ZIP_DEFLATED) as archive:
        for name, (data, mode) in sorted(files.items()):
            info = zipfile.ZipInfo(PREFIX + '/' + name, date_time=(2020, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | mode) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, data)


def verify_extract(path, destination, files):
    with zipfile.ZipFile(path) as archive:
        expected = [PREFIX + '/' + name for name in sorted(files)]
        if archive.namelist() != expected or archive.testzip() is not None:
            raise ValueError('archive membership/integrity mismatch')
        for name, (data, mode) in sorted(files.items()):
            member = PREFIX + '/' + name
            if archive.read(member) != data or (archive.getinfo(member).external_attr >> 16) != (stat.S_IFREG | mode):
                raise ValueError('archive bytes/mode mismatch')
            output = destination / member
            output.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with output.open('xb') as stream:
                stream.write(data)
            output.chmod(mode)
    return destination / PREFIX


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    out = args.output
    if not out.is_absolute() or out != out.resolve() or out.exists() or out.is_symlink() or ROOT in out.parents:
        parser.error('fresh absolute output outside source tree required')
    files = payload(ROOT)
    out.mkdir(mode=0o700, parents=True)
    archive = out / (PREFIX + '-source.zip')
    archive_bytes(archive, files)
    extracted = verify_extract(archive, out / 'extracted', files)
    result = subprocess.run(['bash', str(extracted / 'tests/check.sh'), str(out / 'verification')], cwd=extracted, capture_output=True, text=True, timeout=600)
    (out / 'verification.log').write_text(result.stdout + result.stderr)
    if result.returncode:
        raise SystemExit('standalone verification failed; see ' + str(out / 'verification.log'))
    assert payload(ROOT) == files
    assert payload(extracted) == files
    swift = (out / 'verification/swift-tests.log').read_text()
    counts = re.findall(r'Executed (\d+) tests?, with (\d+) failures?', swift)
    if not counts or int(counts[-1][1]) != 0:
        raise ValueError('missing successful XCTest totals')
    manifest = {name: {'sha256': hashlib.sha256(data).hexdigest(), 'mode': oct(mode)} for name, (data, mode) in files.items()}
    report = {'kind': 'local source release candidate; not tagged or published', 'file_count': len(files),
              'files': manifest, 'archive': archive.name, 'archive_sha256': hashlib.sha256(archive.read_bytes()).hexdigest(),
              'standalone_tests': 'passed', 'swift_tests': int(counts[-1][0]), 'release_build': 'passed',
              'native_gui_acceptance': 'not performed by this command'}
    (out / 'release-report.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({k: v for k, v in report.items() if k != 'files'}, indent=2))


if __name__ == '__main__':
    main()
