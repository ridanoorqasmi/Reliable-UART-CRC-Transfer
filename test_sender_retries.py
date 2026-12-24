import unittest

import reliable_sender as sender


def make_response(status, sequence):
    """Build a valid FPGA-style response packet."""
    body = bytes([status, sequence])
    checksum = sender.crc16(body)

    return (
        sender.START_MARKER
        + body
        + checksum.to_bytes(2, byteorder="big")
    )


class FakeSerial:
    """
    Simulates a serial connection.

    Each item in 'replies' is sent back after a write.
    Use None to simulate no response.
    """

    def __init__(self, replies):
        self.replies = list(replies)
        self.writes = []
        self.receive_buffer = bytearray()

    def write(self, data):
        self.writes.append(bytes(data))

        if self.replies:
            reply = self.replies.pop(0)

            if reply is not None:
                self.receive_buffer.extend(reply)

        return len(data)

    def flush(self):
        pass

    def read(self, size=1):
        if not self.receive_buffer:
            return b""

        result = bytes(self.receive_buffer[:size])
        del self.receive_buffer[:size]
        return result


class SenderRetryTests(unittest.TestCase):

    def setUp(self):
        # Keep simulated timeouts short.
        self.original_timeout = sender.RESPONSE_TIMEOUT
        sender.RESPONSE_TIMEOUT = 0.01

        self.packet = sender.build_data_packet(0, b"HELLO")

    def tearDown(self):
        sender.RESPONSE_TIMEOUT = self.original_timeout

    def test_ack_first_attempt(self):
        port = FakeSerial([
            make_response(sender.ACK, 0)
        ])

        result = sender.send_with_retry(
            port, self.packet, 0, "ACK first attempt"
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 1)

    def test_nack_then_ack(self):
        port = FakeSerial([
            make_response(sender.NACK, 0),
            make_response(sender.ACK, 0),
        ])

        result = sender.send_with_retry(
            port, self.packet, 0, "NACK then ACK"
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)
        self.assertEqual(port.writes[0], port.writes[1])

    def test_timeout_then_ack(self):
        port = FakeSerial([
            None,
            make_response(sender.ACK, 0),
        ])

        result = sender.send_with_retry(
            port, self.packet, 0, "Timeout then ACK"
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)
        self.assertEqual(port.writes[0], port.writes[1])

    def test_all_attempts_timeout(self):
        port = FakeSerial([None, None, None, None])

        result = sender.send_with_retry(
            port, self.packet, 0, "All attempts timeout"
        )

        self.assertFalse(result)
        self.assertEqual(len(port.writes), 4)

    def test_wrong_sequence_is_ignored(self):
        port = FakeSerial([
            make_response(sender.ACK, 1),
            make_response(sender.ACK, 0),
        ])

        result = sender.send_with_retry(
            port, self.packet, 0, "Wrong sequence then ACK"
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)

    def test_corrupted_response_is_ignored(self):
        corrupted = bytearray(make_response(sender.ACK, 0))
        corrupted[-1] ^= 0x01

        port = FakeSerial([
            bytes(corrupted),
            make_response(sender.ACK, 0),
        ])

        result = sender.send_with_retry(
            port, self.packet, 0, "Corrupted response then ACK"
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)