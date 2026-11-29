"""Interrupt the launcher server's query worker while a retained SELECT is pending.

Signed-read outages and readiness withdrawal execute in server_application_faults
on both storage profiles; this schedule checks the real launcher composition.
"""
import os
from pathlib import Path
import signal
import time

from harness.launcher_roles import server_role_pid
from harness.processes import command


class ReadinessOutage:
    config_suffix = "/station-query/config.json"

    def __init__(self, installation, launcher):
        self.installation, self.launcher = installation, launcher
        self.recovery = None
        self.cleanup_restart_started = False
        self.cleanup_restart_completed = False

    def __enter__(self):
        self.before = server_role_pid(self.launcher, self.config_suffix)
        os.kill(self.before, signal.SIGSTOP)
        deadline = time.monotonic() + 5
        while '\nState:\tT' not in Path(f'/proc/{self.before}/status').read_text():
            assert time.monotonic() < deadline
            time.sleep(.01)
        return self

    def recover(self, deadline):
        started = time.monotonic()
        os.kill(self.before, signal.SIGKILL)
        while time.monotonic() < deadline:
            try:
                current = server_role_pid(self.launcher, self.config_suffix)
            except AssertionError:
                current = None
            if current is not None and current != self.before:
                assert self.config_suffix not in command(self.before)
                self.recovery = {'old_role': self.before, 'replacement_role': current,
                                 'replacement_seconds': round(time.monotonic()-started, 3)}
                return self.recovery
            time.sleep(.1)
        raise AssertionError('Server did not replace its interrupted query worker')

    def __exit__(self, *_):
        if self.config_suffix in command(self.before):
            os.kill(self.before, signal.SIGCONT)
        self.cleanup_restart_started = True
        self.launcher.restart('node')
        self.cleanup_restart_completed = True
