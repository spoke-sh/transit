"""Inspect a settled Exchange through a separate Board principal and revoke its grant."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from interfaces.board.station_actor import viewer
from runner.paths import ROOT


def inspect(board, profile, url, file, phase, *, state_name, status, terminal_code, browser):
    phase("viewer")
    actor = json.loads(file("binding").read_bytes())["actor"]
    selected = json.loads(file("inspection").read_bytes())
    route = "/api/v1/station/capture"
    with viewer(board, profile.parent, url, actor) as (origin, fetch):
        response = fetch(route, selected)
        observed = response["observation"]
        assert observed["capture_id"] == selected["capture_id"] and observed["declaration"] == selected["expected"]
        assert observed["phase"] == "complete" and observed["disposition"] == "observed"
        assert observed["native"]["phase"] == "observed" and int(observed["native"]["position"]) > 0
        assert response["protocol_status"] == status and observed["terminal"]["code"] == terminal_code
        assert int(observed["coverage"]["bytes"]) > 0
        fetch(route, dict(selected, expected="00" * 32), 409)
        if browser:
            marker = file("browser-observed")
            env = dict(os.environ, BOARD_TEST_URL=origin, BOARD_CAPTURE_PID=selected["pid"],
                       BOARD_CAPTURE_ID=selected["capture_id"], BOARD_CAPTURE_DIGEST=selected["expected"],
                       BOARD_CAPTURE_STATE=state_name, BOARD_CAPTURE_STATUS=str(status), BOARD_CAPTURE_OBSERVED=str(marker))
            child = subprocess.Popen(["vp","exec","--filter","@transit/board-web","playwright","test","station-capture.spec.ts"],
                                     cwd=ROOT, env=env)
            try:
                deadline = time.monotonic() + 100
                while not marker.exists() and child.poll() is None and time.monotonic() < deadline:
                    time.sleep(.1)
                assert marker.exists(), "Browser did not observe the authorized capture"
                phase("ungrant")
                assert child.wait(timeout=40) == 0
            finally:
                if child.poll() is None:
                    child.terminate()
                    child.wait(timeout=15)
        else:
            phase("ungrant")
        fetch(route, selected, 403)


if __name__ == "__main__":
    from runtime.station.transactional import exercise_http
    from storage.tables.direct_table_service import run
    node, caller, worker, server, library, host, board, *flags = sys.argv[1:]
    assert flags in ([], ["--browser"])
    def exercise(caller, profile, url, restart):
        result = exercise_http(caller, worker, server, profile, url, restart, "http_success",
                               (library, host), board=board, browser=bool(flags))
        assert result["passed"] and result["peer_requests"] == 1
    run(node, caller, "station-transaction", station_case=exercise)
