"""Forward signed Transit requests for the transactional HTTP and gRPC fixtures."""
from contextlib import contextmanager
from http.client import HTTPConnection
import json
import threading
import time


class TransitProxy:
    def __init__(self, port, secrets):
        self.port = port
        self.secrets = secrets
        self.retries = {}
        self._provisioning = threading.Event()
        self.recovered = threading.Event()

    @contextmanager
    def provision(self):
        # The helper runs synchronously with no worker traffic. Each fresh
        # installation must recover its own receipt before any worker starts.
        self.recovered.clear()
        self._provisioning.set()
        try:
            yield
        finally:
            self._provisioning.clear()
        assert self.recovered.is_set(), "Provisioning did not recover the original command receipt"

    def forward(self, path, body, headers):
        setup = self._provisioning.is_set() and path in ("/v1/query", "/v1/command", "/table/v1")
        receipt = None
        for attempt in range(3):
            conn = HTTPConnection("127.0.0.1", self.port, timeout=30)
            try:
                conn.request("POST", path, body, headers)
                response = conn.getresponse()
                data = response.read()
            finally:
                conn.close()

            assert all(secret not in data for secret in self.secrets), "Secret leaked in Transit response"
            if not setup:
                return response, data

            if path == "/v1/command" and attempt == 0 and response.status == 200 and not self.recovered.is_set():
                # Withhold one real acceptance. A new sequence could duplicate
                # a mutation, so replay only the already signed bytes.
                receipt = json.loads(data)
                reason = "injected_after_acceptance"
            elif response.status == 503 and attempt < 2:
                refusal = json.loads(data)
                if refusal not in ({"err": "HttpCapacity"}, {"err": "ControlCapacity"}, {"err": "AuthorityUnavailable"}):
                    break
                reason = refusal["err"]
            else:
                break
            self.retries[reason] = self.retries.get(reason, 0) + 1
            time.sleep(.05)

        if receipt is not None:
            assert response.status == 200 and json.loads(data) == receipt and receipt["position"] > 0
            self.recovered.set()
        return response, data
