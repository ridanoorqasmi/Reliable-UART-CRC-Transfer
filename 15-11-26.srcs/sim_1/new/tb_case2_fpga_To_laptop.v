`timescale 1ns / 1ps

module tb_case2_fpga_to_laptop;

    // Accelerated UART settings for simulation.
    localparam integer CLK_FREQ = 100_000_000;
    localparam integer BAUD_RATE = 10_000_000;
    localparam integer CLKS_PER_BIT = CLK_FREQ / BAUD_RATE;

    // "Hello!" followed by ten padding bytes.
    localparam [127:0] PAYLOAD =
        128'h48656C6C6F2100000000000000000000;

    reg clk = 0;
    always #5 clk = ~clk;

    reg rst = 1;
    reg laptop_tx = 1;
    wire fpga_tx;

    reg [7:0] read_address = 0;
    wire [7:0] read_data;

    wire transfer_active;
    wire message_complete;
    wire response_overflow;

    wire [15:0] message_length;
    wire [15:0] bytes_received;

    wire [7:0] laptop_rx_data;
    wire laptop_rx_done;
    wire laptop_rx_busy;
    wire laptop_rx_error;

    reg [7:0] response_bytes [0:31];

    integer response_count = 0;
    integer completion_count = 0;
    integer uart_error_count = 0;
    integer overflow_count = 0;
    integer failures = 0;
    integer checks = 0;

    integer i;
    integer wait_cycles;

    reg [15:0] packet_crc;
    reg [15:0] received_crc;
    reg [15:0] calculated_crc;

    // --------------------------------------------------
    // FPGA system under test
    // --------------------------------------------------

    reliable_receiver #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE),
        .TIMEOUT_CYCLES(1000)
    ) dut (
        .clk(clk),
        .rst(rst),

        .uart_rx_pin(laptop_tx),
        .uart_tx_pin(fpga_tx),

        .read_address(read_address),
        .read_data(read_data),

        .transfer_active(transfer_active),
        .message_complete(message_complete),
        .message_length(message_length),
        .bytes_received(bytes_received),

        .response_overflow(response_overflow)
    );

    // --------------------------------------------------
    // UART receiver representing the laptop
    // --------------------------------------------------

    uart_rx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE)
    ) laptop_receiver (
        .clk(clk),
        .rst(rst),
        .rx(fpga_tx),

        .rx_data(laptop_rx_data),
        .rx_done(laptop_rx_done),
        .rx_busy(laptop_rx_busy),
        .rx_error(laptop_rx_error)
    );

    // --------------------------------------------------
    // Capture bytes returned by the FPGA
    // --------------------------------------------------

    always @(negedge clk) begin
        if (!rst) begin
            if (laptop_rx_done) begin
                if (response_count < 32) begin
                    response_bytes[response_count] =
                        laptop_rx_data;

                    response_count = response_count + 1;
                end
                else begin
                    $fatal(1, "Response capture buffer overflow");
                end
            end

            if (message_complete)
                completion_count = completion_count + 1;

            if (laptop_rx_error)
                uart_error_count = uart_error_count + 1;

            if (response_overflow)
                overflow_count = overflow_count + 1;
        end
    end

    // --------------------------------------------------
    // Independent CRC-16 reference
    // Polynomial = 1021, initial value = FFFF
    // --------------------------------------------------

    function [15:0] crc_byte;
        input [15:0] previous_crc;
        input [7:0] value;

        reg [15:0] c;
        integer bit_index;

        begin
            c = previous_crc ^ {value, 8'h00};

            for (
                bit_index = 0;
                bit_index < 8;
                bit_index = bit_index + 1
            ) begin
                if (c[15])
                    c = (c << 1) ^ 16'h1021;
                else
                    c = c << 1;
            end

            crc_byte = c;
        end
    endfunction

    // --------------------------------------------------
    // PASS/FAIL checker
    // --------------------------------------------------

    task check;
        input condition;
        input [511:0] label_text;

        begin
            checks = checks + 1;

            if (condition === 1'b1) begin
                $display("PASS: %0s", label_text);
            end
            else begin
                failures = failures + 1;
                $display("FAIL: %0s", label_text);
            end
        end
    endtask

    // --------------------------------------------------
    // Send one UART byte from laptop to FPGA
    // --------------------------------------------------

    task send_uart_byte;
        input [7:0] value;

        integer bit_index;

        begin
            @(negedge clk);

            // Start bit.
            laptop_tx = 0;
            repeat (CLKS_PER_BIT) @(negedge clk);

            // Data bits, LSB first.
            for (
                bit_index = 0;
                bit_index < 8;
                bit_index = bit_index + 1
            ) begin
                laptop_tx = value[bit_index];
                repeat (CLKS_PER_BIT) @(negedge clk);
            end

            // Stop bit.
            laptop_tx = 1;
            repeat (CLKS_PER_BIT) @(negedge clk);
        end
    endtask

    // --------------------------------------------------
    // Check a six-byte ACK response
    // --------------------------------------------------

    task check_ack;
        input integer first_byte;
        input [7:0] expected_sequence;

        integer cycles;
        reg [15:0] expected_crc;

        begin
            cycles = 0;

            while (
                (response_count < first_byte + 6) &&
                (cycles < 3000)
            ) begin
                @(posedge clk);
                #1;
                cycles = cycles + 1;
            end

            expected_crc = crc_byte(
                crc_byte(16'hFFFF, 8'h06),
                expected_sequence
            );

            check(
                response_count >= first_byte + 6,
                "ACK received before timeout"
            );

            if (response_count >= first_byte + 6) begin
                check(
                    (response_bytes[first_byte] === 8'hA5) &&
                    (response_bytes[first_byte + 1] === 8'h5A) &&
                    (response_bytes[first_byte + 2] === 8'h06) &&
                    (response_bytes[first_byte + 3] ===
                        expected_sequence) &&
                    (response_bytes[first_byte + 4] ===
                        expected_crc[15:8]) &&
                    (response_bytes[first_byte + 5] ===
                        expected_crc[7:0]),

                    "ACK markers, status, sequence and CRC are correct"
                );
            end

            repeat (20) @(posedge clk);
            #1;
        end
    endtask

    // --------------------------------------------------
    // Main test
    // --------------------------------------------------

    initial begin
        $display("CASE 2: FPGA -> Laptop UART readback of Hello!");

        repeat (5) @(posedge clk);
        #1 rst = 0;

        repeat (10) @(posedge clk);

        // ----------------------------------------------
        // Step 1: START a six-byte transfer
        // ----------------------------------------------

        packet_crc = crc_byte(
            crc_byte(
                crc_byte(
                    crc_byte(16'hFFFF, 8'h02),
                    8'hFF
                ),
                8'h00
            ),
            8'h06
        );

        send_uart_byte(8'hA5);
        send_uart_byte(8'h5A);
        send_uart_byte(8'h02);
        send_uart_byte(8'hFF);
        send_uart_byte(8'h00);
        send_uart_byte(8'h06);
        send_uart_byte(packet_crc[15:8]);
        send_uart_byte(packet_crc[7:0]);

        check_ack(0, 8'hFF);

        check(
            transfer_active === 1'b1,
            "Transfer active after START"
        );

        check(
            message_length === 16'd6,
            "Announced message length is 6"
        );

        check(
            bytes_received === 16'd0,
            "No payload stored before DATA"
        );

        check(
            completion_count == 0,
            "No premature completion pulse"
        );

        // ----------------------------------------------
        // Step 2: Send Hello! in a DATA packet
        // ----------------------------------------------

        packet_crc = crc_byte(
            crc_byte(
                crc_byte(16'hFFFF, 8'h01),
                8'h00
            ),
            8'h06
        );

        // DATA CRC includes all 16 payload bytes.
        for (i = 0; i < 16; i = i + 1) begin
            packet_crc = crc_byte(
                packet_crc,
                PAYLOAD[127 - i*8 -: 8]
            );
        end

        send_uart_byte(8'hA5);
        send_uart_byte(8'h5A);
        send_uart_byte(8'h01);
        send_uart_byte(8'h00);
        send_uart_byte(8'h06);

        for (i = 0; i < 16; i = i + 1) begin
            send_uart_byte(PAYLOAD[127 - i*8 -: 8]);
        end

        send_uart_byte(packet_crc[15:8]);
        send_uart_byte(packet_crc[7:0]);

        check_ack(6, 8'h00);

        check(
            bytes_received === 16'd6,
            "Exactly six message bytes accepted"
        );

        check(
            message_length === 16'd6,
            "Message length remains six"
        );

        check(
            transfer_active === 1'b0,
            "Transfer inactive after completion"
        );

        check(
            completion_count == 1,
            "Exactly one message_complete pulse"
        );

        check(
            message_complete === 1'b0,
            "Completion pulse returned low"
        );

        // Confirm memory contents before requesting readback.
        for (i = 0; i < 6; i = i + 1) begin
            read_address = i;
            #1;

            check(
                read_data === PAYLOAD[127 - i*8 -: 8],
                "Stored byte matches Hello!"
            );

            $display(
                "  address=%0d expected=%02h actual=%02h",
                i,
                PAYLOAD[127 - i*8 -: 8],
                read_data
            );
        end

        check(
            response_count == 12,
            "Setup produced exactly two ACKs"
        );

        // ----------------------------------------------
        // Step 3: Request UART readback
        //
        // Request:
        // A5 5A 04 FF 00 00 CRC_H CRC_L
        // ----------------------------------------------

        packet_crc = crc_byte(
            crc_byte(
                crc_byte(
                    crc_byte(16'hFFFF, 8'h04),
                    8'hFF
                ),
                8'h00
            ),
            8'h00
        );

        send_uart_byte(8'hA5);
        send_uart_byte(8'h5A);
        send_uart_byte(8'h04);
        send_uart_byte(8'hFF);
        send_uart_byte(8'h00);
        send_uart_byte(8'h00);
        send_uart_byte(packet_crc[15:8]);
        send_uart_byte(packet_crc[7:0]);

        // ----------------------------------------------
        // Step 4: Receive the readback frame
        //
        // Expected:
        // A5 5A 03 00 06 48 65 6C 6C 6F 21 1E 77
        //
        // First 12 captured bytes are the two setup ACKs.
        // Readback occupies response_bytes[12] to [24].
        // ----------------------------------------------

        wait_cycles = 0;

        while (
            (response_count < 25) &&
            (wait_cycles < 5000)
        ) begin
            @(posedge clk);
            #1;
            wait_cycles = wait_cycles + 1;
        end

        check(
            response_count >= 25,
            "Complete readback received before timeout"
        );

        if (response_count >= 25) begin

            check(
                (response_bytes[12] === 8'hA5) &&
                (response_bytes[13] === 8'h5A),
                "Readback markers are A5 5A"
            );

            check(
                response_bytes[14] === 8'h03,
                "Readback packet type is 03"
            );

            check(
                {response_bytes[15], response_bytes[16]}
                    === 16'd6,
                "Readback length is six bytes"
            );

            // Compare every returned message byte.
            for (i = 0; i < 6; i = i + 1) begin

                check(
                    response_bytes[17 + i] ===
                        PAYLOAD[127 - i*8 -: 8],
                    "UART readback byte matches original message"
                );

                $display(
                    "  byte=%0d expected=%02h received=%02h",
                    i,
                    PAYLOAD[127 - i*8 -: 8],
                    response_bytes[17 + i]
                );
            end

            // CRC covers received TYPE, LENGTH and DATA.
            // Markers and received CRC bytes are excluded.
            calculated_crc = 16'hFFFF;

            for (i = 14; i <= 22; i = i + 1) begin
                calculated_crc = crc_byte(
                    calculated_crc,
                    response_bytes[i]
                );
            end

            received_crc = {
                response_bytes[23],
                response_bytes[24]
            };

            check(
                received_crc === calculated_crc,
                "Readback CRC is correct"
            );

            $display(
                "Readback message: %c%c%c%c%c%c",
                response_bytes[17],
                response_bytes[18],
                response_bytes[19],
                response_bytes[20],
                response_bytes[21],
                response_bytes[22]
            );

            $display(
                "CRC: received=%04h calculated=%04h",
                received_crc,
                calculated_crc
            );
        end

        // Allow final stop bit and unexpected extra bytes.
        repeat (200) @(posedge clk);
        #1;

        check(
            response_count == 25,
            "Exactly 13 readback bytes, with no padding"
        );

        check(
            completion_count == 1,
            "Readback did not repeat transfer completion"
        );

        check(
            (bytes_received === 16'd6) &&
            (transfer_active === 1'b0),
            "Completed transfer status preserved after readback"
        );

        check(
            uart_error_count == 0,
            "No UART errors at laptop receiver"
        );

        check(
            overflow_count == 0,
            "No response queue overflow"
        );

        // ----------------------------------------------
        // Final result
        // ----------------------------------------------

        $display(
            "Checks: %0d, Failures: %0d",
            checks,
            failures
        );

        if (failures != 0)
            $fatal(1, "CASE 2 RESULT: FAIL");

        $display("CASE 2 RESULT: PASS");
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "CASE 2 FAIL: watchdog timeout");
    end

endmodule