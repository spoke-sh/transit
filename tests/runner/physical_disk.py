"""Coordinate local proofs that use the same physical /var/tmp across checkouts."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import sys
import time


@contextmanager
def private_directory(root):
    # Lock directories directly. Never unlink a waiter's lock inode.
    root.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError(f'Expected a private proof directory: {root}')
        yield fd
    finally:
        os.close(fd)


@contextmanager
def admission(mode, *, parent=Path('/var/tmp')):
    if mode is None:
        yield
        return
    # Checkout-local and Nix TMPDIR locks cannot coordinate clean clones.
    root = parent / f'transit-proof-disk-{os.getuid()}'
    lock = {'shared': fcntl.LOCK_SH, 'exclusive': fcntl.LOCK_EX}[mode]
    with private_directory(root) as disk:
        # Serialize acquisition only. Once an exclusive waiter is draining
        # active readers, new shared jobs must not jump ahead and starve it.
        with private_directory(root / 'entry') as entry:
            waiting = None
            for fd, operation in ((entry, fcntl.LOCK_EX), (disk, lock)):
                try:
                    fcntl.flock(fd, operation | fcntl.LOCK_NB)
                except BlockingIOError:
                    if waiting is None:
                        waiting = time.monotonic()
                        print(f'Waiting for {mode} physical disk access before starting proof', file=sys.stderr, flush=True)
                    fcntl.flock(fd, operation)
        if waiting is not None:
            print(f'Physical disk wait: {time.monotonic() - waiting:.2f}s', file=sys.stderr, flush=True)
        yield


def driver_mode(driver, args):
    # Hold one admission across every child, restart and statement run. The
    # gate's children run directly. Reassessing saved records needs no disk.
    if driver == 'performance/storage/sync_control.py':
        return 'exclusive'
    if driver == 'performance/console/installed_sql.py':
        return 'exclusive'
    if driver == 'performance/console/console_latency.py' and '--read-work' in args:
        return 'exclusive'
    if driver == 'performance/console/gate.py':
        if any(arg == '--from-dir' or arg.startswith('--from-dir=') for arg in args):
            return None
        return 'exclusive'
    if driver in ('performance/load/scenarios.py',
                  'interfaces/installation/server_logging.py',
                  'interfaces/installation/server_board_package.py',
                  'interfaces/installation/server_direct_collection.py',
                  'query/execution/query_transactional.py',
                  'storage/providers/growing.py',
                  'runtime/effects/grpc_transactional.py',
                  'runtime/effects/grpc_worker.py',
                  'runtime/effects/http_transactional.py',
                  'runtime/effects/http_worker.py',
                  'runtime/station/server_activation.py',
                  'interfaces/installation/server_managed_tables.py'):
        return 'exclusive'
    if driver == 'storage/tables/direct_table_service.py':
        # Wait before starting any fixture deadline. The writer, readers,
        # workers and compactor within each proof still run concurrently.
        mode = args[2] if len(args) > 2 else None  # node, caller, mode
        if mode in ('managed', 'maintenance', 'station-transaction', 'exchange-storage', 'exchange-lifecycle-gc'):
            return 'exclusive'
        return 'shared'
    if driver.startswith('interfaces/installation/server_') or driver in (
        'interfaces/installation/server.py', 'interfaces/native/growing_service.py',
        'storage/local/local_owner_recovery.py', 'storage/local/local_payload_service.py',
    ):
        return 'shared'
    return None
