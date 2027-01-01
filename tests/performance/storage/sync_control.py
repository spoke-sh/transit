"""Measure synchronous local file publication separately from database work."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import errno
import hashlib
import json
import math
import mmap
import os
from pathlib import Path
import platform
import struct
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


# Disposable segment experiment. This cannot open or upgrade a database.
# One aligned slot covers the measured one-Table redo plus a bounded header.
SLOT = BLOCK * 4
PAYLOAD = 14384
SLOTS = 16
HEADER = struct.Struct('<QQI32s')
FRONTIER = struct.Struct('<Q32s')
SEGMENT_MODES = ('segment-fsync', 'segment-data', 'segment-direct')
SEAL_MODES = ('seal-fsync', 'seal-data', 'seal-direct')


def initialize(root, directory):
    for generation in range(COUNT // SLOTS):
        with (root / str(generation)).open('xb', buffering=0) as file:
            write(file.fileno(), bytes(SLOT * SLOTS), 0, False)
            os.fsync(file.fileno())
    with (root / 'frontier').open('xb', buffering=0) as file:
        frontier = FRONTIER.pack(0, bytes(32))
        write(file.fileno(), frontier + hashlib.sha256(frontier).digest(), 0, False)
        os.fsync(file.fileno())
    os.fsync(directory)


def private_frontier(file, end, digest):
    body = FRONTIER.pack(end, digest)
    write(file.fileno(), body + hashlib.sha256(body).digest(), 0, False)
    os.fsync(file.fileno())


def publish(root, directory, worker, fd, mode, slot, index, previous):
    generation, position = divmod(index, SLOTS)
    HEADER.pack_into(slot, 0, generation, index, PAYLOAD, previous)
    digest = hashlib.sha256(slot).digest()
    with (root / 'pending').open('xb', buffering=0) as file:
        future = worker.submit(private_frontier, file, index + 1, digest)
        try:
            write(fd, slot, SLOT * position, mode == 'segment-direct')
            if mode == 'segment-data':
                os.fdatasync(fd)
            elif mode == 'segment-fsync':
                os.fsync(fd)
        finally:
            # Join on every path before either descriptor can close.
            future.result()
    os.replace(root / 'pending', root / 'frontier')
    os.fsync(directory)
    return digest


def reopen(root, expected):
    raw = (root / 'frontier').read_bytes()
    if len(raw) != FRONTIER.size + 32 or hashlib.sha256(raw[:-32]).digest() != raw[-32:]:
        raise ValueError('invalid frontier')
    end, confirmed = FRONTIER.unpack_from(raw)
    if end > COUNT:
        raise ValueError('frontier out of bounds')
    previous = bytes(32)
    for index in range(end):
        generation, position = divmod(index, SLOTS)
        with (root / str(generation)).open('rb', buffering=0) as file:
            if os.fstat(file.fileno()).st_size != SLOT * SLOTS:
                raise ValueError('wrong segment length')
            slot = os.pread(file.fileno(), SLOT, SLOT * position)
        if len(slot) != SLOT or HEADER.unpack_from(slot) != (generation, index, PAYLOAD, previous):
            raise ValueError('invalid slot')
        start = index * PAYLOAD
        if slot[HEADER.size:HEADER.size + PAYLOAD] != expected[start:start + PAYLOAD]:
            raise ValueError('changed payload')
        previous = hashlib.sha256(slot).digest()
    if previous != confirmed:
        raise ValueError('frontier mismatch')
    return end


def marker(seed, index, digest=None):
    # Neither zeroes nor a stale generation represent an unused slot.
    key = seed + struct.pack('<Q', index)
    pattern = hashlib.sha256(key + (b'unused' if digest is None else b'sealed' + digest)).digest()
    return pattern * (BLOCK // len(pattern))


def initialize_seals(root, directory, seed):
    for generation in range(COUNT // SLOTS):
        blank = b''.join(marker(seed, generation * SLOTS + i) for i in range(SLOTS))
        with (root / str(generation)).open('xb', buffering=0) as file:
            write(file.fileno(), bytes(SLOT * SLOTS) + blank, 0, False)
            os.fsync(file.fileno())
    os.fsync(directory)


def store(fd, mode, buf, offset):
    direct = mode.endswith('-direct')
    write(fd, buf, offset, direct)
    if not direct:
        (os.fdatasync if mode.endswith('-data') else os.fsync)(fd)


def seal(fd, mode, slot, stamp, index, previous, seed):
    generation, position = divmod(index, SLOTS)
    HEADER.pack_into(slot, 0, generation, index, PAYLOAD, previous)
    digest = hashlib.sha256(slot).digest()
    stamp[:] = marker(seed, index, digest)
    store(fd, mode, slot, position * SLOT)
    store(fd, mode, stamp, SLOTS * SLOT + position * BLOCK)
    return digest


def inspect_seals(root, seed):
    """Read the entire bounded inventory. Never guess past an invalid marker."""
    previous = bytes(32)
    count = 0
    for generation in range(COUNT // SLOTS):
        with (root / str(generation)).open('rb', buffering=0) as file:
            fd = file.fileno()
            if os.fstat(fd).st_size != (SLOT + BLOCK) * SLOTS:
                raise ValueError('wrong segment length')
            for position in range(SLOTS):
                index = generation * SLOTS + position
                stamp = os.pread(fd, BLOCK, SLOTS * SLOT + position * BLOCK)
                if stamp == marker(seed, index):
                    continue
                if count != index:
                    raise ValueError('publication gap')
                slot = os.pread(fd, SLOT, SLOT * position)
                if len(slot) != SLOT or HEADER.unpack_from(slot) != (generation, index, PAYLOAD, previous):
                    raise ValueError('invalid slot')
                previous = hashlib.sha256(slot).digest()
                if stamp != marker(seed, index, previous):
                    raise ValueError('invalid seal')
                count += 1
    return count, previous


def segments(root, mode, data):
    """Time the entire publication after initializing all names."""
    direct = mode.endswith('-direct')
    sealed = mode in SEAL_MODES
    seed = os.urandom(32)
    with tempfile.TemporaryDirectory(dir=root) as tmp, mmap.mmap(-1, SLOT) as slot, mmap.mmap(-1, BLOCK) as stamp:
        path = Path(tmp)
        unavailable = probe(path, mode, slot)
        if sealed and direct and not unavailable:
            unavailable = probe(path, mode, stamp, 'probe-seal')
        if unavailable:
            return dict(unavailable=unavailable)
        with ExitStack() as stack:
            directory = os.open(path, os.O_DIRECTORY)
            stack.callback(os.close, directory)
            start = time.monotonic_ns()
            if sealed:
                initialize_seals(path, directory, seed)
            else:
                initialize(path, directory)
            setup_ns = time.monotonic_ns() - start
            worker = stack.enter_context(ThreadPoolExecutor(max_workers=1))
            previous = bytes(32)
            singles, pairs = [], []
            for generation in range(COUNT // SLOTS):
                fd = os.open(path / str(generation), os.O_WRONLY | (os.O_DIRECT if direct else 0))
                try:
                    for position in range(SLOTS):
                        index = generation * SLOTS + position
                        offset = index * PAYLOAD
                        slot[HEADER.size:HEADER.size + PAYLOAD] = data[offset:offset + PAYLOAD]
                        start = time.monotonic_ns()
                        if index % 2 == 0:
                            pair_start = start
                        if sealed:
                            previous = seal(fd, mode, slot, stamp, index, previous, seed)
                        else:
                            previous = publish(path, directory, worker, fd, mode, slot, index, previous)
                        end = time.monotonic_ns()
                        singles.append(end - start)
                        if index % 2:
                            pairs.append(end - pair_start)
                finally:
                    os.close(fd)
        if sealed:
            if inspect_seals(path, seed) != (COUNT, previous):
                raise ValueError('incomplete sealed publication')
        elif reopen(path, data) != COUNT:
            raise ValueError('incomplete publication')
        return dict(setup_ns=setup_ns, bytes_per_write=SLOT, seal_bytes=BLOCK if sealed else 0, writes_ns=singles, pairs_ns=pairs)


def probe(path, mode, data, name='probe'):
    direct = mode.endswith('-direct')
    if direct and not all(hasattr(os, key) for key in ('O_DIRECT', 'pwritev', 'RWF_DSYNC')):
        return 'missing direct API'
    if not direct and not mode.endswith('-fsync') and not hasattr(os, 'fdatasync'):
        return 'missing data sync API'
    if mode.endswith('-fsync'):
        return None
    try:
        fd = os.open(path / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                     (os.O_DIRECT if direct else 0), 0o600)
        try:
            write(fd, data, 0, direct)
            if not direct:
                os.fdatasync(fd)
        finally:
            os.close(fd)
    except OSError as exc:
        if exc.errno not in UNSUPPORTED:
            raise
        return errno.errorcode[exc.errno]
    return None


def measure(root, mode, data):
    """One ready writer. Time a pair directly, including the first wait."""
    direct = mode == 'fixed-direct'
    size = BLOCK * (16 if mode == 'fixed-group' else 1)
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
        with memoryview(data)[:size] as block:
            unavailable = probe(Path(tmp), mode, block)
        if unavailable:
            return dict(unavailable=unavailable)
        sync = os.fsync if mode.endswith('fsync') or direct else os.fdatasync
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
        if mode.endswith('-fsync') or not all('unavailable' in s for s in rows):
            raise ValueError('inconsistent capability')
        return dict(unavailable=True)
    result = {}
    for field, count in [('writes_ns', COUNT), ('pairs_ns', COUNT // 2)]:
        if any(len(s[field]) != count for s in rows):
            raise ValueError('incomplete sample')
        values = sorted(t for s in rows for t in s[field])
        result[field] = {f'p{p}': values[math.ceil(p * len(values) / 100) - 1] for p in (50, 95, 99)}
    return result


def preferred(results):
    # Rank the measured mount only. A missing capability supplies no sample.
    return min((name for name in results if not results[name].get('unavailable')),
               key=lambda name: results[name]['writes_ns']['p95'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--parent', type=Path, default=Path('/var/tmp'))
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--segments', action='store_true')
    args = parser.parse_args()
    modes = SEGMENT_MODES + SEAL_MODES if args.segments else MODES
    run = segments if args.segments else measure
    root = args.parent.resolve(strict=True)
    with args.output.open('x') as output, mmap.mmap(-1, BLOCK * COUNT * 16) as data:
        def emit(event, **fields):
            print(json.dumps(dict(event=event, **fields)), file=output, flush=True)
        emit('manifest', kernel=platform.release(), parent=str(root), device=root.stat().st_dev,
             revision=git('rev-parse', 'HEAD'), dirty=bool(git('status', '--porcelain')),
             driver_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
             rounds=ROUNDS, count=COUNT, modes=modes)
        samples = []
        for r in range(ROUNDS):
            data[:] = os.urandom(len(data))
            order = modes[r % len(modes):] + modes[:r % len(modes)]
            for mode in order:
                emit('attempt', round=r, mode=mode)
                sample = dict(round=r, mode=mode, **run(root, mode, data))
                samples.append(sample)
                emit('sample', **sample)
        results = {mode: summary(samples, mode) for mode in modes}
        emit('complete', summary=results, **({'lowest_p95': preferred(results)} if args.segments else {}))


if __name__ == '__main__':
    main()
