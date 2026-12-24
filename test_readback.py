import unittest

import reliable_sender as sender
from test_sender_retries import FakeSerial


def make_readback_frame(data):
    """Create an FPGA-style readback frame."""
    body = (
        bytes([sender.READBACK_TYPE])
        + len(data).to_bytes(2, byteorder="big")
        + data
    )

    return sender.with_crc(body)


class ReadbackTests(unittest.TestCase):

    def setUp(self):
        # Keep timeout tests quick.
        self.original_timeout = sender.READBACK_TIMEOUT
        sender.READBACK_TIMEOUT = 0.01

        self.message = b"ABCDE"

    def tearDown(self):
        sender.READBACK_TIMEOUT = self.original_timeout

    def test_valid_readback(self):
        """A correct frame should pass on the first request."""
        port = FakeSerial([
            make_readback_frame(self.message)
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 1)

        self.assertEqual(
            port.writes[0],
            bytes.fromhex("A5 5A 04 FF 00 00 81 52"),
        )

    def test_timeout_then_success(self):
        """A missing frame should cause another request."""
        port = FakeSerial([
            None,
            make_readback_frame(self.message),
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)
        self.assertEqual(port.writes[0], port.writes[1])

    def test_bad_crc_then_success(self):
        """A corrupted readback CRC should cause a retry."""
        corrupted = bytearray(
            make_readback_frame(self.message)
        )

        # Flip one bit in the CRC.
        corrupted[-1] ^= 0x01

        port = FakeSerial([
            bytes(corrupted),
            make_readback_frame(self.message),
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)

    def test_wrong_data_then_success(self):
        """
        A frame may have a correct CRC but contain the wrong
        message. Python should compare it with the original.
        """
        port = FakeSerial([
            make_readback_frame(b"ABCDF"),
            make_readback_frame(self.message),
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)

    def test_wrong_length_then_success(self):
        """A frame with the wrong length should be ignored."""
        port = FakeSerial([
            make_readback_frame(b"ABC"),
            make_readback_frame(self.message),
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 2)

    def test_all_readback_attempts_timeout(self):
        """Stop after the initial request and three retries."""
        port = FakeSerial([
            None,
            None,
            None,
            None,
        ])

        result = sender.request_readback_with_retry(
            port,
            self.message,
        )

        self.assertFalse(result)
        self.assertEqual(len(port.writes), 4)

    def test_maximum_length(self):
        """Check that Python accepts a 256-byte readback."""
        message = bytes(range(256))

        port = FakeSerial([
            make_readback_frame(message)
        ])

        result = sender.request_readback_with_retry(
            port,
            message,
        )

        self.assertTrue(result)
        self.assertEqual(len(port.writes), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)