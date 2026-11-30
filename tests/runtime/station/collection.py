"""Recover a staged turn through collection on the same installed disk authority."""
import json
from pathlib import Path
import subprocess
import sys
import time

from runtime.station.transactional import exercise
from storage.tables.direct_table_service import configure_queue_transfers, run, settle_queue_transfer


def main(node, caller, collector):
    def population(caller, profile, url, restart):
        def pool(phase):
            subprocess.run([caller, url, f"station-transaction-pool-{phase}", str(profile)], check=True, timeout=300)

        def transfer(phase):
            subprocess.run([caller, url, f"automatic-queue-transfer-{phase}", str(profile)], check=True, timeout=180)

        def collect(phase, cut=None):
            def offline(settings):
                # Reopen the same exclusive owner for each bounded slice. The
                # durable cursor and the original fence must survive each exit.
                while True:
                    output = subprocess.check_output(
                        [collector, settings["local_directory"], "station", phase], timeout=180)
                    observation = json.loads(output)
                    print(json.dumps(dict(collection=phase, **observation)), flush=True)
                    if phase == "cut":
                        break
                    assert observation["position"] == cut["position"]
                    if observation["phase"] == {"mark": "wait", "sweep": "complete"}[phase]:
                        break
                if phase == "mark":
                    configure_queue_transfers(settings, Path(profile).parent)
                elif phase == "sweep":
                    # The transfer has settled. Reopen its recorded outcome with
                    # both the maintenance owner and its worker stopped.
                    del settings["table"]["queue_transfers"]
                return observation

            return restart(maintenance=(phase == "mark"), offline=offline)

        def collect_with_pending_turn():
            cut = collect("cut")
            # Accept and settle independent work after the cut, with the
            # original staged actor and its input still waiting for recovery.
            exercise(node, caller, Path(profile).parent, profile, url, restart, scenarios=("small",))
            mark = collect("mark", cut)
            assert mark["position"] == cut["position"] and mark["phase"] == "wait"
            # Resume the dead-letter worker from its first observed original,
            # and retain its single destination claim across the physical sweep.
            settle_queue_transfer(caller, url, profile, transfer_basis, lambda: restart(maintenance=True))
            pool("verify")
            time.sleep(max(0, (cut["grace_until_ms"] + 1) / 1000 - time.time()))
            sweep = collect("sweep", cut)
            assert sweep["position"] == cut["position"] and sweep["phase"] == "complete"
            assert sweep["reclaimed_objects"] > 0
            transfer("reopen")

        pool("create")
        transfer("prepare")
        transfer_basis = Path(f"{profile}.automatic-queue-transfer").read_bytes()
        exercise(node, caller, Path(profile).parent, profile, url, restart,
                 scenarios=("staged",), interrupted=collect_with_pending_turn)
        pool("verify")

    run(node, caller, "station-transaction", station_case=population)


if __name__ == "__main__":
    main(*sys.argv[1:])
