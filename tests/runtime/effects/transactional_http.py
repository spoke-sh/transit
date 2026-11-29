"""Qualify the installed transactional worker and signed replay against a durable object tier."""
from pathlib import Path
import sys

from runtime.station.transactional import HTTP_CASES, exercise_followups, exercise_http, exercise_preparation
from storage.providers.cold_storage import ColdStore
from storage.tables.direct_table_service import run


def qualify(node, caller, worker, server, library, host):
    with ColdStore() as tier:
        def install(schedule):
            run(node, caller, "station-transaction", station_case=schedule, station_storage=tier.native_config())

        def normal(caller, profile, url, restart):
            assert exercise_preparation(caller, profile, url, restart)["peer_connections"] == 0
            for case in HTTP_CASES:
                if case == "http_followups":
                    assert exercise_followups(caller, server, profile, url, restart)["peer_requests"] == 5
                    continue
                result = exercise_http(caller, worker, server, profile, url, restart, case, (library, host))
                assert result["passed"], result
        install(normal)
        for fault in ("published", "retirement"):
            def notification(caller, profile, url, restart):
                result = exercise_http(caller, worker, server, profile, url, restart, "http_success",
                                       (library, host), fault=fault)
                assert result["passed"] and result["worker_sigkill"] and result["peer_requests"] == 1
            install(notification)
        count = tier.native_data_objects()
        assert count > 0, "No immutable native objects reached the configured tier"
        print(f"HTTP Exchange recovery verified {count} immutable tier objects, two original caller notification receipts and scoped replay.")


if __name__ == "__main__":
    qualify(*(str(Path(arg).resolve(strict=True)) for arg in sys.argv[1:]))

