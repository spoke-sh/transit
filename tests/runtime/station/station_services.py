"""Exercise declared call, timer and supervision services against disk-backed owners."""
from pathlib import Path

from runtime.station.transactional import exercise
from storage.tables.direct_table_service import run as with_authority


def run(node, caller, server):
    def services(binary, profile, url, restart):
        exercise(node, binary, Path(profile).parent, profile, url, restart, server,
                 scenarios=("calls", "timers_pool", "services", "server_services"))

    with_authority(node, caller, "station-transaction", station_case=services)
