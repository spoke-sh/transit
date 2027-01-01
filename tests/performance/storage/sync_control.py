"""Measure synchronous local file publication separately from database work."""
import argparse
import errno
import hashlib
import json
import math
import mmap
import os
from pathlib import Path
import platform
import tempfile
import time

from performance.storage.storage_benchmark import git

# Keep data, file count and total writes bounded even on large hosts.
BLOCK = 4096
COUNT = 64
ROUNDS = 8
MODES = ('grow-fsync', 'grow-data', 'fixed-fsync', 'fixed-data', 'fixed-direct', 'fixed-group')
UNSUPPORTED = {errno.EINVAL, errno.EOPNOTSUPP, errno.ENOSYS}


def write(fd, data, offset, direct):
    if direct:
        size = os.pwritev(fd, [data], offset, os.RWF_DSYNC)
    else:
        size = os.pwrite(fd, data, offset)
    if size != len(data):
        raise OSError(errno.EIO, 'short write')


def measure(root, mode, data):
    """One ready writer. Time a pair directly, including the first wait."""
    direct = mode == 'fixed-direct'
    if direct and not all(hasattr(os, key) for key in ('O_DIRECT', 'pwritev', 'RWF_DSYNC')):
        return dict(unavailable='missing API')
    size = BLOCK * (16 if mode == 'fixed-group' else 1)
    sync = os.fsync if mode.endswith('fsync') else os.fdatasync
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        path = Path(tmp) / 'segment'
        with path.open('xb', buffering=0) as initial:
            if mode.startswith('fixed'):
                write(initial.fileno(), bytes(size * COUNT), 0, False)
            os.fsync(initial.fileno())
        directory = os.open(tmp, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
        # Probe on a separate inode. A failure on the measured file is fatal.
        if direct:
            try:
                probe = os.open(Path(tmp) / 'probe', os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_DIRECT, 0o600)
                try:
                    with memoryview(data)[:size] as block:
                        write(probe, block, 0, True)
                finally:
                    os.close(probe)
            except OSError as exc:
                if exc.errno not in UNSUPPORTED:
                    raise
                return dict(unavailable=errno.errorcode[exc.errno])
        fd = os.open(path, os.O_WRONLY | (os.O_DIRECT if direct else 0))
        singles, pairs = [], []
        try:
            for i in range(COUNT):
                offset = i * size
                with memoryview(data)[offset:offset + size] as block:
                    start = time.monotonic_ns()
                    if i % 2 == 0:
                        pair_start = start
                    write(fd, block, offset, direct)
                    if not direct:
                        sync(fd)
                    end = time.monotonic_ns()
                    singles.append(end - start)
                    if i % 2:
                        pairs.append(end - pair_start)
        finally:
            os.close(fd)
        if path.read_bytes() != data[:size * COUNT]:
            raise ValueError('reopened bytes differ')
        return dict(bytes_per_write=size, writes_ns=singles, pairs_ns=pairs)


def summary(samples, mode):
    rows = [s for s in samples if s['mode'] == mode]
    if sorted(s['round'] for s in rows) != list(range(ROUNDS)):
        raise ValueError('missing or duplicate round')
    if any('unavailable' in s for s in rows):
        if mode != 'fixed-direct' or not all('unavailable' in s for s in rows):
            raise ValueError('inconsistent capability')
        return dict(unavailable=True)
    result = {}
    for field, count in [('writes_ns', COUNT), ('pairs_ns', COUNT // 2)]:
        if any(len(s[field]) != count for s in rows):
            raise ValueError('incomplete sample')
        values = sorted(t for s in rows for t in s[field])
        result[field] = {f'p{p}': values[math.ceil(p * len(values) / 100) - 1] for p in (50, 95, 99)}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--parent', type=Path, default=Path('/var/tmp'))
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    root = args.parent.resolve(strict=True)
    with args.output.open('x') as output, mmap.mmap(-1, BLOCK * COUNT * 16) as data:
        def emit(event, **fields):
            print(json.dumps(dict(event=event, **fields)), file=output, flush=True)
        emit('manifest', kernel=platform.release(), parent=str(root), device=root.stat().st_dev,
             revision=git('rev-parse', 'HEAD'), dirty=bool(git('status', '--porcelain')),
             driver_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
             rounds=ROUNDS, count=COUNT, modes=MODES)
        samples = []
        for r in range(ROUNDS):
            data[:] = os.urandom(len(data))
            order = MODES[r % len(MODES):] + MODES[:r % len(MODES)]
            for mode in order:
                emit('attempt', round=r, mode=mode)
                sample = dict(round=r, mode=mode, **measure(root, mode, data))
                samples.append(sample)
                emit('sample', **sample)
        emit('complete', summary={mode: summary(samples, mode) for mode in MODES})


if __name__ == '__main__':
    main()
