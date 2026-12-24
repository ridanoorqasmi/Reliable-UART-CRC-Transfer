import binascii


def calculate_crc(data: bytes) -> int:
    """
    CRC-16/IBM-3740, also called CRC-16/CCITT-FALSE.

    Polynomial:    0x1021
    Initial value: 0xFFFF
    Reflection:    disabled
    Final XOR:     0x0000
    """
    return binascii.crc_hqx(data, 0xFFFF)


def check_case(name: str, data: bytes, expected: int) -> bool:
    actual = calculate_crc(data)
    passed = actual == expected

    result = "PASS" if passed else "FAIL"

    print(
        f"{result}: {name}"
        f" | expected = 0x{expected:04X}"
        f" | calculated = 0x{actual:04X}"
    )

    return passed


def make_example_fields(
    sequence: int,
    message: bytes,
) -> bytes:
    """
    Build the fields covered by our packet CRC.

    Type:     1 byte
    Sequence: 1 byte
    Length:   1 byte
    Data:     16 bytes, padded with zeros
    """
    if not 1 <= len(message) <= 16:
        raise ValueError("Message must contain 1 to 16 bytes")

    example_type = 0x01  # Example only; not finalized yet.
    length = len(message)

    padded_data = message + bytes(16 - length)

    return bytes([example_type, sequence, length]) + padded_data


def main():
    original = make_example_fields(0x00, b"HELLO")
    changed_data = make_example_fields(0x00, b"IELLO")
    changed_sequence = make_example_fields(0x01, b"HELLO")

    cases = [
        ("Empty input", b"", 0xFFFF),
        ("ASCII 123456789", b"123456789", 0x29B1),
        ("16 zero bytes", bytes(16), 0x6A0A),
        ("16 FF bytes", bytes([0xFF]) * 16, 0x6A4B),
        ("Original packet: HELLO", original, 0x1B0B),
        ("Changed data: IELLO", changed_data, 0xB32F),
        ("Changed sequence number", changed_sequence, 0xEB3A),
    ]

    print("====================================")
    print(" PYTHON CRC-16 REFERENCE TESTS")
    print("====================================")

    results = []

    for name, data, expected in cases:
        results.append(check_case(name, data, expected))

    # The original packet's CRC is attached high byte first.
    original_crc = calculate_crc(original)
    crc_bytes = original_crc.to_bytes(2, byteorder="big")

    print("\nOriginal packet CRC bytes:")
    print(f"High byte = 0x{crc_bytes[0]:02X}")
    print(f"Low byte  = 0x{crc_bytes[1]:02X}")

    # Demonstrate the comparison planned for Phase 4.
    print("\nSimulated receiver comparisons:")

    received_crc = int.from_bytes(crc_bytes, byteorder="big")

    comparison_cases = [
        ("Original data + original CRC", original, received_crc, True),
        ("Changed data + original CRC", changed_data, received_crc, False),
        ("Changed sequence + original CRC", changed_sequence, received_crc, False),
        ("Original data + changed CRC", original, received_crc ^ 0x0001, False),
    ]

    for name, received_data, attached_crc, expected_match in comparison_cases:
        calculated = calculate_crc(received_data)
        actual_match = calculated == attached_crc
        passed = actual_match == expected_match

        results.append(passed)

        print(
            f"{'PASS' if passed else 'FAIL'}: {name}"
            f" | calculated = 0x{calculated:04X}"
            f" | attached = 0x{attached_crc:04X}"
        )

    failures = results.count(False)

    print("\n====================================")
    print(" PYTHON CRC-16 TEST RESULTS")
    print("====================================")
    print(f"Tests completed: {len(results)}")
    print(f"Failures: {failures}")

    if failures == 0:
        print("OVERALL RESULT: PASS")
    else:
        print("OVERALL RESULT: FAIL")


if __name__ == "__main__":
    main()