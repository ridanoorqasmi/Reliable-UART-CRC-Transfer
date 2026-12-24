import argparse
import binascii
import time

import serial


START_MARKER = bytes([0xA5, 0x5A])

START_TYPE = 0x02
DATA_TYPE = 0x01
READBACK_TYPE = 0x03
READBACK_REQUEST_TYPE = 0x04

ACK = 0x06
NACK = 0x15

START_SEQUENCE = 0xFF

PAYLOAD_SIZE = 16
MAX_MESSAGE_SIZE = 256

# One initial attempt plus three retries.
MAX_RETRIES = 3

RESPONSE_TIMEOUT = 1.0
READBACK_TIMEOUT = 1.0


def crc16(data):
    """
    CRC-16/IBM-3740:
    polynomial 0x1021, initial value 0xFFFF,
    no reflection and no final XOR.
    """
    return binascii.crc_hqx(data, 0xFFFF)


def with_crc(body):
    """Add the marker and a high-byte-first CRC."""
    checksum = crc16(body)

    return (
        START_MARKER
        + body
        + checksum.to_bytes(2, byteorder="big")
    )


def build_start_packet(message_length):
    """
    START:
    A5 5A | 02 | FF | length high | length low | CRC
    """
    if not 1 <= message_length <= MAX_MESSAGE_SIZE:
        raise ValueError(
            "Message length must be from 1 to 256 bytes."
        )

    body = (
        bytes([START_TYPE, START_SEQUENCE])
        + message_length.to_bytes(2, byteorder="big")
    )

    return with_crc(body)


def build_data_packet(sequence, data):
    """
    DATA:
    A5 5A | 01 | sequence | length | 16-byte payload | CRC
    """
    if not 0 <= sequence <= 0xFF:
        raise ValueError("Sequence must fit in one byte.")

    if not 1 <= len(data) <= PAYLOAD_SIZE:
        raise ValueError("DATA must contain 1 to 16 bytes.")

    padded_payload = data.ljust(PAYLOAD_SIZE, b"\x00")

    body = (
        bytes([DATA_TYPE, sequence, len(data)])
        + padded_payload
    )

    return with_crc(body)


def build_readback_request():
    """
    Readback request:
    A5 5A | 04 | FF | 00 | 00 | CRC

    CRC over 04 FF 00 00 = 8152.
    """
    body = bytes([
        READBACK_REQUEST_TYPE,
        0xFF,
        0x00,
        0x00,
    ])

    return with_crc(body)


def packet_hex(packet):
    """Format bytes for readable console output."""
    return " ".join(f"{byte:02X}" for byte in packet)


def read_response(port, expected_sequence, timeout):
    """
    Wait for an ACK/NACK response:

    A5 5A | status | sequence | CRC high | CRC low

    Ignore invalid CRCs, invalid status bytes and responses
    for a different sequence until the deadline expires.
    """
    deadline = time.monotonic() + timeout
    buffer = bytearray()

    while time.monotonic() < deadline:
        chunk = port.read(1)

        if not chunk:
            continue

        buffer.extend(chunk)

        while len(buffer) >= 2:
            marker_index = buffer.find(START_MARKER)

            if marker_index < 0:
                # Keep an ending A5 in case 5A comes next.
                if buffer[-1] == 0xA5:
                    buffer[:] = b"\xA5"
                else:
                    buffer.clear()

                break

            if marker_index > 0:
                del buffer[:marker_index]

            if len(buffer) < 6:
                break

            candidate = bytes(buffer[:6])

            status = candidate[2]
            sequence = candidate[3]

            received_crc = int.from_bytes(
                candidate[4:6],
                byteorder="big",
            )

            calculated_crc = crc16(candidate[2:4])

            if (
                received_crc != calculated_crc
                or status not in (ACK, NACK)
            ):
                # Shift one byte and look for another marker.
                del buffer[0]
                continue

            del buffer[:6]

            if sequence != expected_sequence:
                print(
                    f"  Ignoring response for sequence "
                    f"{sequence:02X}; "
                    f"expecting {expected_sequence:02X}."
                )
                continue

            if status == ACK:
                return "ACK"

            return "NACK"

    return "TIMEOUT"


def send_with_retry(port, packet, sequence, description):
    """
    Send a packet once, then retry up to MAX_RETRIES times
    after a NACK or timeout.
    """
    total_attempts = MAX_RETRIES + 1

    for attempt in range(1, total_attempts + 1):
        print(
            f"\n{description}: "
            f"attempt {attempt}/{total_attempts}"
        )
        print(f"  Sending: {packet_hex(packet)}")

        port.write(packet)
        port.flush()

        response = read_response(
            port,
            expected_sequence=sequence,
            timeout=RESPONSE_TIMEOUT,
        )

        print(f"  Response: {response}")

        if response == "ACK":
            return True

        if attempt < total_attempts:
            print("  Retrying the same packet...")

    return False


def read_readback_frame(port, expected_length, timeout):
    """
    Receive one readback frame:

    A5 5A | 03 | length high | length low |
    message bytes | CRC high | CRC low

    CRC covers type, length and message bytes.

    Returns message bytes if a valid frame is received.
    Returns None if no valid frame arrives before timeout.
    """
    deadline = time.monotonic() + timeout
    buffer = bytearray()

    while time.monotonic() < deadline:
        chunk = port.read(1)

        if not chunk:
            continue

        buffer.extend(chunk)

        while len(buffer) >= 2:
            marker_index = buffer.find(START_MARKER)

            if marker_index < 0:
                if buffer[-1] == 0xA5:
                    buffer[:] = b"\xA5"
                else:
                    buffer.clear()

                break

            if marker_index > 0:
                del buffer[:marker_index]

            # Need marker, type and two length bytes.
            if len(buffer) < 5:
                break

            frame_type = buffer[2]

            if frame_type != READBACK_TYPE:
                # This marker does not begin a readback frame.
                del buffer[0]
                continue

            frame_length = int.from_bytes(
                buffer[3:5],
                byteorder="big",
            )

            if not 1 <= frame_length <= MAX_MESSAGE_SIZE:
                print(
                    f"  Ignoring invalid readback length: "
                    f"{frame_length}."
                )
                del buffer[0]
                continue

            # 2 marker + 1 type + 2 length + payload + 2 CRC.
            total_frame_size = 7 + frame_length

            if len(buffer) < total_frame_size:
                break

            frame = bytes(buffer[:total_frame_size])

            body = frame[2:-2]

            received_crc = int.from_bytes(
                frame[-2:],
                byteorder="big",
            )

            calculated_crc = crc16(body)

            if received_crc != calculated_crc:
                print("  Ignoring readback frame with incorrect CRC.")
                del buffer[0]
                continue

            del buffer[:total_frame_size]

            if frame_length != expected_length:
                print(
                    f"  Ignoring readback length {frame_length}; "
                    f"expecting {expected_length}."
                )
                continue

            return frame[5:-2]

    return None


def request_readback_with_retry(port, original_message):
    """
    Request the stored FPGA message and compare it with
    the original bytes.

    Retries if the readback frame is missing, invalid,
    or does not match the original.
    """
    request_packet = build_readback_request()
    total_attempts = MAX_RETRIES + 1

    for attempt in range(1, total_attempts + 1):
        print(
            f"\nREADBACK: "
            f"attempt {attempt}/{total_attempts}"
        )
        print(f"  Request: {packet_hex(request_packet)}")

        port.write(request_packet)
        port.flush()

        returned_message = read_readback_frame(
            port,
            expected_length=len(original_message),
            timeout=READBACK_TIMEOUT,
        )

        if returned_message is None:
            print("  No valid readback frame received.")

        elif returned_message != original_message:
            print("  Readback CRC passed, but the data differs.")
            print(f"  Sent:     {packet_hex(original_message)}")
            print(f"  Received: {packet_hex(returned_message)}")

        else:
            print("  Readback CRC: PASS")
            print(f"  Returned bytes: {packet_hex(returned_message)}")

            try:
                returned_text = returned_message.decode("utf-8")
                print(f"  Returned text: {returned_text}")
            except UnicodeDecodeError:
                print("  Returned bytes are not valid UTF-8 text.")

            print("  Comparison with original: PASS")
            return True

        if attempt < total_attempts:
            print("  Requesting readback again...")

    return False


def transfer_message(port, message_bytes):
    """
    Send START, followed by DATA packets.

    This function returns True only after every packet
    receives the expected ACK.
    """
    start_packet = build_start_packet(len(message_bytes))

    if not send_with_retry(
        port,
        start_packet,
        START_SEQUENCE,
        "START",
    ):
        print("\nTransfer failed: START was not acknowledged.")
        return False

    sequence = 0

    for offset in range(0, len(message_bytes), PAYLOAD_SIZE):
        chunk = message_bytes[offset:offset + PAYLOAD_SIZE]
        packet = build_data_packet(sequence, chunk)

        if not send_with_retry(
            port,
            packet,
            sequence,
            f"DATA packet {sequence}",
        ):
            print(
                f"\nTransfer failed at DATA packet {sequence}."
            )
            return False

        sequence += 1

    print(
        f"\nAll {len(message_bytes)} bytes were "
        "acknowledged by the FPGA."
    )

    return True


def self_test():
    """Check packet creation and CRCs without an FPGA."""
    print("Running packet-building tests...\n")

    # Standard CRC reference.
    assert crc16(b"123456789") == 0x29B1

    # START packet for a five-byte message.
    start = build_start_packet(5)

    assert start == bytes.fromhex(
        "A5 5A 02 FF 00 05 F6 6E"
    )

    # DATA packet for HELLO.
    hello = build_data_packet(0, b"HELLO")

    assert len(hello) == 23
    assert hello[-2:] == bytes.fromhex("1B 0B")

    # FPGA response CRCs.
    assert crc16(bytes.fromhex("06 FF")) == 0xA959
    assert crc16(bytes.fromhex("06 00")) == 0xB7A9
    assert crc16(bytes.fromhex("15 01")) == 0xF1A8

    # Readback request.
    request = build_readback_request()

    assert request == bytes.fromhex(
        "A5 5A 04 FF 00 00 81 52"
    )

    # Readback frame body for ABCDE:
    # type 03 + length 0005 + ABCDE.
    readback_body = bytes.fromhex(
        "03 00 05 41 42 43 44 45"
    )

    assert crc16(readback_body) == 0x1F13

    print(f"START packet:    {packet_hex(start)}")
    print(f"HELLO packet:    {packet_hex(hello)}")
    print(f"Readback request: {packet_hex(request)}")
    print("ABCDE readback CRC: 1F 13")

    print("\nOVERALL RESULT: PASS")


def main():
    parser = argparse.ArgumentParser(
        description=(
            "Send a message to the FPGA and verify its readback."
        )
    )

    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Check packet creation without a serial port.",
    )

    parser.add_argument(
        "--port",
        help="Serial port, for example COM3.",
    )

    parser.add_argument(
        "--message",
        help="Message to send as UTF-8 text.",
    )

    args = parser.parse_args()

    if args.self_test:
        self_test()
        return

    if not args.port or args.message is None:
        parser.error(
            "Provide --port and --message, or use --self-test."
        )

    message_bytes = args.message.encode("utf-8")

    if not 1 <= len(message_bytes) <= MAX_MESSAGE_SIZE:
        parser.error(
            "The UTF-8 message must be between 1 and 256 bytes."
        )

    print(f"Opening {args.port} at 115200 baud...")

    try:
        with serial.Serial(
            port=args.port,
            baudrate=115200,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=0.05,
            write_timeout=1.0,
        ) as port:

            transfer_ok = transfer_message(
                port,
                message_bytes,
            )

            if not transfer_ok:
                raise SystemExit(1)

            readback_ok = request_readback_with_retry(
                port,
                message_bytes,
            )

            if not readback_ok:
                print(
                    "\nTransfer was acknowledged, but "
                    "readback verification failed."
                )
                raise SystemExit(1)

    except (serial.SerialException, OSError) as error:
        print(f"\nSerial port error: {error}")
        raise SystemExit(1)

    print("\nOVERALL RESULT: TRANSFER AND READBACK VERIFIED")


if __name__ == "__main__":
    main()