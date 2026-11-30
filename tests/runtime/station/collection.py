"""Recover a staged turn through collection on the same installed disk authority."""
import json
from pathlib import Path
import subprocess
import sys
import time

from runtime.station.transactional import exercise
from storage.tables.direct_table_service import run


def main(node, caller, collector):
    def population(caller, profile, url, restart):
        def pool(phase):
            subprocess.run([caller, url, f"station-transaction-pool-{phase}", str(profile)], check=True, timeout=300)

        def collect(phase):
            records = []

            def offline(settings):
                output = subprocess.check_output([collector, settings["local_directory"], "station", phase], timeout=1200)
                records.append(json.loads(output))

            restart(offline=offline)
            return records[0]

        def collect_with_pending_turn():
            cut = collect("cut")
            # Accept and settle independent work after the cut, with the
            # original staged actor and its input still waiting for recovery.
            exercise(node, caller, Path(profile).parent, profile, url, restart, scenarios=("small",))
            mark = collect("mark")
            assert mark["position"] == cut["position"] and mark["phase"] == "wait"
            pool("verify")
            time.sleep(max(0, (cut["grace_until_ms"] + 1) / 1000 - time.time()))
            sweep = collect("sweep")
            assert sweep["position"] == cut["position"] and sweep["phase"] == "complete"
            assert sweep["reclaimed_objects"] > 0

        pool("create")
        exercise(node, caller, Path(profile).parent, profile, url, restart,
                 scenarios=("staged",), interrupted=collect_with_pending_turn)
        pool("verify")

    run(node, caller, "station-transaction", station_case=population)


if __name__ == "__main__":
    main(*sys.argv[1:])
