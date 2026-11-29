"""Exercise the installed Station ABI and port against declarative data owners."""
import os
from pathlib import Path
import sys

from interfaces.native.station_codec_host import run as codecs
from runtime.station.behavior_abi import malformed_input, qualify
from storage.tables.direct_table_service import run as service


def run(node, caller, library, host, query_host, server, *, observe_blocked=None):
    node, caller, library, host, query_host, server = (
        str(Path(path).resolve(strict=True)) for path in (node, caller, library, host, query_host, server)
    )
    # Pool retirement, scope destruction and host replacement must make progress
    # even when the OS schedules the authority and both callers on a single CPU.
    affinity = os.sched_getaffinity(0) if hasattr(os, 'sched_getaffinity') else None
    try:
        if affinity:
            os.sched_setaffinity(0, {min(affinity)})
        codecs(host, library)
        service(node, caller, 'abi', library, host)
        service(node, caller, 'station-transaction',
                station_case=lambda *fixture: qualify(library, host, None, *fixture))
        def blocked(*fixture):
            observed = malformed_input(library, host, *fixture)
            assert observed == dict(blocked_observations=2, input_unchanged=True, state_unchanged=True, consumed_inputs=0)
            if observe_blocked:
                observe_blocked(observed)
        service(node, caller, 'station-transaction', station_case=blocked)
        service(node, caller, 'retained-host', query_host, server)
    finally:
        if affinity:
            os.sched_setaffinity(0, affinity)


if __name__ == '__main__':
    run(*sys.argv[1:])
