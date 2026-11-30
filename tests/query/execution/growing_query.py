"""Exercise the retained database query owner across process and disk replacement."""
import argparse
import os

from storage.tables.direct_table_service import run as direct_service


def run(node, caller, *, finish_pages=1):
    affinity = os.sched_getaffinity(0) if hasattr(os, "sched_getaffinity") else None
    try:
        if affinity:
            os.sched_setaffinity(0, {min(affinity)})
        direct_service(node, caller, "retained-input", retained_finish_pages=finish_pages)
    finally:
        if affinity:
            os.sched_setaffinity(0, affinity)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("node")
    parser.add_argument("caller")
    parser.add_argument("--finish-pages", type=int, default=1)
    args = parser.parse_args()
    if not 0 <= args.finish_pages <= 1024:
        parser.error("--finish-pages must be between 0 and 1024")
    run(args.node, args.caller, finish_pages=args.finish_pages)
