## Reliable Data Transfer over UART Using CRC-16

This project implements a reliable communication system between a computer and a **Nexys A7-100T FPGA** using UART. It was developed as a Digital System Design CEP to demonstrate how data can be transferred, checked, and recovered when transmission errors occur.

A Python program running on the computer sends a message to the FPGA. The message is divided into smaller packets, and each packet includes a **CRC-16 checksum** for error detection. The FPGA checks the received packets and responds with an acknowledgment. If a packet is corrupted or an acknowledgment is not received, the sender retransmits it. Sequence numbers help prevent a retransmitted packet from being stored twice.

Once the transfer is complete, the computer can read the message back from the FPGA and compare it with the original data. The system supports messages of **1 to 256 bytes**, with data packets carrying up to **16 bytes** each.

**Key features**

- UART communication at **115200 baud**
- CRC-16 error detection
- ACK/NACK responses and automatic retransmission
- Sequence numbers for duplicate prevention
- FPGA memory storage and message readback
- Verilog-based hardware design and Python-based sender
- Simulation and test scripts for verification

**Tools and technologies:** Verilog HDL, Python, Xilinx Vivado, UART, and Nexys A7-100T FPGA.
