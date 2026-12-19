#!/usr/bin/env python3
"""Combine the two native runtime builds, OCI indexes and handbook for publication."""
import argparse
import json
from pathlib import Path
import shutil

from package_release import sha256
from release_brew import formula
from release_oci import combine, checksums


def verify(directory, manifest, expected, metadata):
    if set(manifest['assets']) != expected or {p.name for p in directory.iterdir()} != expected | metadata:
        raise ValueError(f'unexpected release inventory in {directory}')
    for name, digest in manifest['assets'].items():
        if Path(name).name != name or sha256(directory / name) != digest:
            raise ValueError(f'archive checksum/path mismatch: {name}')


def assemble(runtime, arm64, handbook):
    manifest = json.loads((runtime / 'release-manifest.json').read_text())
    arm = json.loads((arm64 / 'release-manifest.json').read_text())
    docs = json.loads((handbook / 'handbook-manifest.json').read_text())
    version = manifest['release']
    for field in ('release', 'source_revision', 'definition', 'identity'):
        if arm[field] != manifest[field] or docs[field] != manifest[field]:
            raise ValueError(f'release {field} mismatch')
    if arm['flake_lock_sha256'] != manifest['flake_lock_sha256']:
        raise ValueError('runtime flake lock mismatch')
    for arch, directory, data in (('x86_64', runtime, manifest), ('aarch64', arm64, arm)):
        if data['target'] != f'{arch}-linux-musl':
            raise ValueError('incorrect runtime architecture')
        verify(directory, data, {f'transit-{version}-linux-{arch}.tar.gz', f'transit-{version}.tgz', 'install.sh'},
               {'release-manifest.json', 'SHA256SUMS', 'images'})
    verify(handbook, docs, {f'transit-handbook-{version}.tar.gz'}, {'handbook-manifest.json'})

    manifest['platforms'] = {name: {key: data[key] for key in ('target', 'binaries')}
                             for name, data in (('x86_64', manifest), ('aarch64', arm))}
    manifest['images'] = combine(runtime / 'images', arm64 / 'images',
                                 manifest['images'], arm['images'], version)
    checksums(runtime / 'images')
    arm_asset = f'transit-{version}-linux-aarch64.tar.gz'
    shutil.copy2(arm64 / arm_asset, runtime / arm_asset)
    manifest['assets'][arm_asset] = arm['assets'][arm_asset]
    (runtime / 'transit.rb').write_text(formula(manifest))
    manifest['assets']['transit.rb'] = sha256(runtime / 'transit.rb')
    for path in handbook.iterdir():
        shutil.copy2(path, runtime / path.name)
        manifest['assets'][path.name] = sha256(runtime / path.name)
    (runtime / 'release-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    (runtime / 'SHA256SUMS').write_text(''.join(
        f'{sha256(path)}  {path.name}\n' for path in sorted(runtime.iterdir())
        if path.is_file() and path.name != 'SHA256SUMS'))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('runtime', type=Path)
    parser.add_argument('--arm64', required=True, type=Path)
    parser.add_argument('--handbook', required=True, type=Path)
    args = parser.parse_args()
    assemble(args.runtime, args.arm64, args.handbook)
