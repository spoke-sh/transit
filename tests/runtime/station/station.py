"""Qualify installed Station workers, services, refusal and retained lifetimes."""
import os
from pathlib import Path
import sys

from runtime.station import declared_ledger, station_lifetime, station_local_services, station_services
from storage.tables.direct_table_service import run as with_authority


def run(node, caller, server, cli, ledger, operations):
    os.environ["TEST_TRANSIT_OPERATIONS"] = str(Path(operations).resolve())
    with_authority(node, caller, "station-transaction",
                   station_case=lambda *args: declared_ledger.exercise(ledger, server, *args))
    station_services.run(node, caller, server)
    station_lifetime.run(server, cli)
    station_local_services.run(server, ledger, cli)


if __name__ == "__main__":
    run(*sys.argv[1:])
