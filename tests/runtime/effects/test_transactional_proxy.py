"""Exact provisioning retries stay separate from transactional worker faults."""
import unittest
from unittest.mock import Mock, call, patch

from runtime.effects.transactional_proxy import TransitProxy


BUSY = b'{"err":"AuthorityUnavailable"}'
RECEIPT = b'{"position":42,"pid":7}'


class Provisioning(unittest.TestCase):
    def setUp(self):
        self.proxy = TransitProxy(19104, (b"private",))
        self.connection = self.enterContext(patch("runtime.effects.transactional_proxy.HTTPConnection"))
        self.sleep = self.enterContext(patch("runtime.effects.transactional_proxy.time.sleep"))
        self.body = b'{"request":{"sequence":12},"signature":"original"}'
        self.headers = {"x-transit-control": "1", "Content-Type": "application/json"}

    def replies(self, *responses):
        self.connection.return_value.getresponse.side_effect = [
            Mock(status=status, read=Mock(return_value=data)) for status, data in responses
        ]

    def forward(self, path="/v1/command"):
        response, data = self.proxy.forward(path, self.body, self.headers)
        return response.status, data

    def test_lost_acceptance_and_transient_refusal_preserve_original_request(self):
        self.replies((200, RECEIPT), (503, BUSY), (200, RECEIPT))
        with self.proxy.provision():
            self.assertEqual(self.forward(), (200, RECEIPT))
        self.assertEqual(self.connection.return_value.request.call_args_list,
                         [call("POST", "/v1/command", self.body, self.headers)] * 3)
        self.assertEqual(self.connection.return_value.close.call_count, 3)
        self.assertEqual(self.proxy.retries, {"injected_after_acceptance": 1, "AuthorityUnavailable": 1})

    def test_only_typed_setup_refusals_retry_and_exhaustion_is_visible(self):
        self.replies((503, BUSY), (503, b'{"err":"ControlCapacity"}'), (503, b'{"err":"HttpCapacity"}'),
                     (503, BUSY), (200, b'{}'), (200, RECEIPT), (200, RECEIPT))
        with self.proxy.provision():
            self.assertEqual(self.forward("/table/v1"), (503, b'{"err":"HttpCapacity"}'))
            self.assertEqual(self.forward("/v1/query"), (200, b'{}'))
            self.assertEqual(self.forward(), (200, RECEIPT))
        self.assertEqual(self.proxy.retries,
                         {"AuthorityUnavailable": 2, "ControlCapacity": 1, "injected_after_acceptance": 1})

    def test_worker_traffic_and_unrecognized_responses_pass_through_once(self):
        self.replies((503, BUSY), (403, BUSY), (503, b'{"err":"Other"}'), (200, RECEIPT), (200, RECEIPT),
                     (503, BUSY), (200, RECEIPT))
        with self.proxy.provision():
            self.assertEqual(self.forward("/other"), (503, BUSY))
            self.assertEqual(self.forward(), (403, BUSY))
            self.assertEqual(self.forward(), (503, b'{"err":"Other"}'))
            self.assertEqual(self.forward(), (200, RECEIPT))
        self.assertEqual(self.forward(), (503, BUSY))
        self.assertEqual(self.forward(), (200, RECEIPT))
        self.assertEqual(self.proxy.retries, {"injected_after_acceptance": 1})

    def test_new_installation_cannot_reuse_previous_receipt_or_accept_changed_result(self):
        self.replies((200, RECEIPT), (200, RECEIPT), (200, RECEIPT), (200, b'{"position":42,"pid":8}'),
                     (503, BUSY))
        with self.proxy.provision():
            self.forward()
        with self.assertRaisesRegex(AssertionError, "original command receipt"):
            with self.proxy.provision():
                pass
        with self.assertRaises(AssertionError):
            with self.proxy.provision():
                self.forward()
        self.assertFalse(self.proxy.recovered.is_set())
        self.assertEqual(self.forward(), (503, BUSY))

    def test_secret_in_intermediate_response_stops_forwarding(self):
        self.replies((503, b'{"err":"private"}'))
        with self.assertRaisesRegex(AssertionError, "Secret leaked"):
            with self.proxy.provision():
                self.forward()
        self.sleep.assert_not_called()


if __name__ == "__main__":
    unittest.main()
