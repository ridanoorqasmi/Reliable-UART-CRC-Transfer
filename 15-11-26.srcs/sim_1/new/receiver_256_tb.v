`timescale 1ns / 1ps

module receiver_256_tb;

    // Accelerated UART settings for simulation.
    localparam integer CLK_FREQ       = 1_000_000;
    localparam integer BAUD_RATE      = 100_000;
    localparam integer CLKS_PER_BIT   = CLK_FREQ / BAUD_RATE;
    localparam integer TIMEOUT_CYCLES = 1000;

    reg clk;
    reg rst;

    // Laptop -> FPGA.
    reg laptop_tx;

    // FPGA -> laptop.
    wire fpga_tx;

    // FPGA memory read interface.
    reg [7:0] read_address;
    wire [7:0] read_data;

    wire        transfer_active;
    wire        message_complete;
    wire [15:0] message_length;
    wire [15:0] bytes_received;
    wire        response_overflow;

    // Laptop-side UART receiver.
    wire [7:0] laptop_rx_data;
    wire       laptop_rx_done;
    wire       laptop_rx_busy;
    wire       laptop_rx_error;

    // Capture all ACKs and the 263-byte readback frame.
    reg [7:0] received_bytes [0:511];

    integer received_count;
    integer uart_error_count;
    integer completion_count;

    integer tests;
    integer failures;

    integer response_start;
    integer readback_start;

    integer packet_number;
    integer byte_number;

    reg [15:0] packet_crc;
    reg [15:0] expected_readback_crc;
    reg [7:0]  generated_byte;

    // -------------------------------------------------------
    // Clock
    // -------------------------------------------------------

    initial clk = 1'b0;

    always #5 clk = ~clk;

    // -------------------------------------------------------
    // FPGA receiver
    // -------------------------------------------------------

    reliable_receiver #(
        .CLK_FREQ       (CLK_FREQ),
        .BAUD_RATE      (BAUD_RATE),
        .TIMEOUT_CYCLES (TIMEOUT_CYCLES)
    ) dut (
        .clk               (clk),
        .rst               (rst),

        .uart_rx_pin       (laptop_tx),
        .uart_tx_pin       (fpga_tx),

        .read_address      (read_address),
        .read_data         (read_data),

        .transfer_active   (transfer_active),
        .message_complete  (message_complete),
        .message_length    (message_length),
        .bytes_received    (bytes_received),

        .response_overflow (response_overflow)
    );

    // -------------------------------------------------------
    // Laptop-side UART receiver
    // -------------------------------------------------------

    uart_rx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) laptop_receiver (
        .clk      (clk),
        .rst      (rst),

        .rx       (fpga_tx),

        .rx_data  (laptop_rx_data),
        .rx_done  (laptop_rx_done),
        .rx_busy  (laptop_rx_busy),
        .rx_error (laptop_rx_error)
    );

    // -------------------------------------------------------
    // Capture UART output and completion pulses
    // -------------------------------------------------------

    always @(negedge clk) begin
        if (rst) begin
            received_count  = 0;
            uart_error_count = 0;
            completion_count = 0;
        end
        else begin
            if (laptop_rx_done) begin
                if (received_count < 512) begin
                    received_bytes[received_count] =
                        laptop_rx_data;

                    received_count = received_count + 1;
                end
                else begin
                    $display("ERROR: Capture buffer overflow");
                end
            end

            if (laptop_rx_error)
                uart_error_count = uart_error_count + 1;

            if (message_complete)
                completion_count = completion_count + 1;
        end
    end

    // -------------------------------------------------------
    // CRC-16/IBM-3740 calculation for testbench packets
    // -------------------------------------------------------

    function [15:0] crc_update;
        input [15:0] previous_crc;
        input [7:0]  next_byte;

        reg [15:0] value;
        integer i;

        begin
            value = previous_crc ^ {next_byte, 8'h00};

            for (i = 0; i < 8; i = i + 1) begin
                if (value[15])
                    value = (value << 1) ^ 16'h1021;
                else
                    value = value << 1;
            end

            crc_update = value;
        end
    endfunction

    // -------------------------------------------------------
    // Send one UART byte
    // -------------------------------------------------------

    task send_uart_byte;
        input [7:0] value;
        integer bit_number;

        begin
            // Start bit.
            @(negedge clk);
            laptop_tx = 1'b0;

            repeat (CLKS_PER_BIT)
                @(negedge clk);

            // Data bits, least significant bit first.
            for (bit_number = 0;
                 bit_number < 8;
                 bit_number = bit_number + 1) begin

                laptop_tx = value[bit_number];

                repeat (CLKS_PER_BIT)
                    @(negedge clk);
            end

            // Stop bit.
            laptop_tx = 1'b1;

            repeat (CLKS_PER_BIT)
                @(negedge clk);
        end
    endtask

    // -------------------------------------------------------
    // Send START for a 256-byte message
    // -------------------------------------------------------

    task send_start_256;
        begin
            // CRC over 02 FF 01 00 = 95FA.
            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h02);
            send_uart_byte(8'hFF);
            send_uart_byte(8'h01);
            send_uart_byte(8'h00);
            send_uart_byte(8'h95);
            send_uart_byte(8'hFA);
        end
    endtask

    // -------------------------------------------------------
    // Send one 16-byte DATA packet
    // -------------------------------------------------------

    task send_full_data_packet;
        input integer sequence_value;

        integer j;
        reg [7:0] payload_byte;
        reg [15:0] crc_value;

        begin
            crc_value = 16'hFFFF;

            // CRC covers type, sequence, length and payload.
            crc_value = crc_update(crc_value, 8'h01);
            crc_value = crc_update(
                crc_value,
                sequence_value[7:0]
            );
            crc_value = crc_update(crc_value, 8'd16);

            for (j = 0; j < 16; j = j + 1) begin
                payload_byte = (sequence_value * 16) + j;
                crc_value = crc_update(crc_value, payload_byte);
            end

            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h01);
            send_uart_byte(sequence_value[7:0]);
            send_uart_byte(8'd16);

            for (j = 0; j < 16; j = j + 1) begin
                payload_byte = (sequence_value * 16) + j;
                send_uart_byte(payload_byte);
            end

            send_uart_byte(crc_value[15:8]);
            send_uart_byte(crc_value[7:0]);
        end
    endtask

    // -------------------------------------------------------
    // Send readback request
    // -------------------------------------------------------

    task send_readback_request;
        begin
            // CRC over 04 FF 00 00 = 8152.
            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h04);
            send_uart_byte(8'hFF);
            send_uart_byte(8'h00);
            send_uart_byte(8'h00);
            send_uart_byte(8'h81);
            send_uart_byte(8'h52);
        end
    endtask

    // -------------------------------------------------------
    // Check ACK response
    // -------------------------------------------------------

    task check_ack;
        input [7:0] expected_sequence;

        integer wait_cycles;
        reg [15:0] expected_crc;

        begin
            expected_crc = crc_update(16'hFFFF, 8'h06);
            expected_crc = crc_update(
                expected_crc,
                expected_sequence
            );

            wait_cycles = 0;

            while ((received_count < response_start + 6) &&
                   (wait_cycles < 3000)) begin

                @(posedge clk);
                #1;
                wait_cycles = wait_cycles + 1;
            end

            tests = tests + 1;

            if (received_count < response_start + 6) begin
                failures = failures + 1;

                $display(
                    "FAIL: ACK timeout for sequence %h",
                    expected_sequence
                );
            end
            else if (
                (received_bytes[response_start]     === 8'hA5) &&
                (received_bytes[response_start + 1] === 8'h5A) &&
                (received_bytes[response_start + 2] === 8'h06) &&
                (received_bytes[response_start + 3] === expected_sequence) &&
                (received_bytes[response_start + 4] === expected_crc[15:8]) &&
                (received_bytes[response_start + 5] === expected_crc[7:0])
            ) begin
                $display(
                    "PASS: ACK for sequence %h",
                    expected_sequence
                );
            end
            else begin
                failures = failures + 1;

                $display(
                    "FAIL: Incorrect ACK for sequence %h",
                    expected_sequence
                );

                $display(
                    "  Received: %h %h %h %h %h %h",
                    received_bytes[response_start],
                    received_bytes[response_start + 1],
                    received_bytes[response_start + 2],
                    received_bytes[response_start + 3],
                    received_bytes[response_start + 4],
                    received_bytes[response_start + 5]
                );
            end

            // Allow the last stop bit to finish.
            repeat (20) @(negedge clk);
        end
    endtask

    // -------------------------------------------------------
    // Main test
    // -------------------------------------------------------

    initial begin
        rst = 1'b1;
        laptop_tx = 1'b1;
        read_address = 8'd0;

        received_count = 0;
        uart_error_count = 0;
        completion_count = 0;

        tests = 0;
        failures = 0;
        response_start = 0;
        readback_start = 0;

        repeat (5) @(negedge clk);
        rst = 1'b0;

        repeat (10) @(negedge clk);

        $display("====================================");
        $display(" 256-BYTE TRANSFER AND READBACK TEST");
        $display("====================================");

        // ---------------------------------------------------
        // 1. START
        // ---------------------------------------------------

        $display("\nTEST: START with message length 256");

        response_start = received_count;
        send_start_256;
        check_ack(8'hFF);

        tests = tests + 1;

        if ((transfer_active === 1'b1) &&
            (message_length === 16'd256) &&
            (bytes_received === 16'd0)) begin

            $display("PASS: FPGA expects 256 bytes");
        end
        else begin
            failures = failures + 1;

            $display(
                "FAIL: START status: active=%b length=%0d bytes=%0d",
                transfer_active,
                message_length,
                bytes_received
            );
        end

        // ---------------------------------------------------
        // 2. Send 16 DATA packets of 16 bytes each.
        //
        // Packet 0: 00 through 0F
        // Packet 1: 10 through 1F
        // ...
        // Packet 15: F0 through FF
        // ---------------------------------------------------

        $display("\nTEST: Send 16 DATA packets");

        for (packet_number = 0;
             packet_number < 16;
             packet_number = packet_number + 1) begin

            response_start = received_count;

            send_full_data_packet(packet_number);
            check_ack(packet_number[7:0]);

            tests = tests + 1;

            if (bytes_received ===
                ((packet_number + 1) * 16)) begin

                $display(
                    "PASS: Total accepted bytes = %0d",
                    bytes_received
                );
            end
            else begin
                failures = failures + 1;

                $display(
                    "FAIL: Expected %0d bytes, got %0d",
                    (packet_number + 1) * 16,
                    bytes_received
                );
            end
        end

        // ---------------------------------------------------
        // 3. Verify completion status
        // ---------------------------------------------------

        $display("\nTEST: Transfer completion");

        tests = tests + 1;

        if ((transfer_active === 1'b0) &&
            (bytes_received === 16'd256) &&
            (completion_count == 1)) begin

            $display("PASS: Transfer completed once at 256 bytes");
        end
        else begin
            failures = failures + 1;

            $display(
                "FAIL: active=%b bytes=%0d completions=%0d",
                transfer_active,
                bytes_received,
                completion_count
            );
        end

        // ---------------------------------------------------
        // 4. Check first and last memory addresses
        // ---------------------------------------------------

        $display("\nTEST: Memory boundary addresses");

        read_address = 8'd0;
        #1;

        tests = tests + 1;

        if (read_data === 8'h00)
            $display("PASS: Memory[0] = 00");
        else begin
            failures = failures + 1;
            $display(
                "FAIL: Memory[0] = %h, expected 00",
                read_data
            );
        end

        read_address = 8'd255;
        #1;

        tests = tests + 1;

        if (read_data === 8'hFF)
            $display("PASS: Memory[255] = FF");
        else begin
            failures = failures + 1;
            $display(
                "FAIL: Memory[255] = %h, expected FF",
                read_data
            );
        end

        // ---------------------------------------------------
        // 5. Request all 256 bytes back
        // ---------------------------------------------------

        $display("\nTEST: Request 256-byte readback");

        readback_start = received_count;
        send_readback_request;

        // Total frame:
        // 2 marker + 1 type + 2 length + 256 data + 2 CRC
        // = 263 bytes.
        begin : WAIT_FOR_READBACK
            integer wait_cycles;

            wait_cycles = 0;

            while ((received_count < readback_start + 263) &&
                   (wait_cycles < 40000)) begin

                @(posedge clk);
                #1;
                wait_cycles = wait_cycles + 1;
            end
        end

        tests = tests + 1;

        if (received_count < readback_start + 263) begin
            failures = failures + 1;

            $display(
                "FAIL: Readback timed out; got %0d of 263 bytes",
                received_count - readback_start
            );
        end
        else begin
            $display("PASS: Received complete 263-byte frame");

            // Check marker, type and length.
            tests = tests + 1;

            if (
                (received_bytes[readback_start]     === 8'hA5) &&
                (received_bytes[readback_start + 1] === 8'h5A) &&
                (received_bytes[readback_start + 2] === 8'h03) &&
                (received_bytes[readback_start + 3] === 8'h01) &&
                (received_bytes[readback_start + 4] === 8'h00)
            ) begin
                $display("PASS: Readback header and length");
            end
            else begin
                failures = failures + 1;
                $display("FAIL: Readback header or length");
            end

            // Calculate the expected CRC over:
            // 03 01 00 followed by 00 through FF.
            expected_readback_crc = 16'hFFFF;

            expected_readback_crc =
                crc_update(expected_readback_crc, 8'h03);

            expected_readback_crc =
                crc_update(expected_readback_crc, 8'h01);

            expected_readback_crc =
                crc_update(expected_readback_crc, 8'h00);

            // Check every returned message byte.
            begin : CHECK_ALL_BYTES
                integer mismatches;

                mismatches = 0;

                for (byte_number = 0;
                     byte_number < 256;
                     byte_number = byte_number + 1) begin

                    generated_byte = byte_number[7:0];

                    expected_readback_crc =
                        crc_update(
                            expected_readback_crc,
                            generated_byte
                        );

                    if (received_bytes[
                            readback_start + 5 + byte_number
                        ] !== generated_byte) begin

                        mismatches = mismatches + 1;

                        if (mismatches <= 5) begin
                            $display(
                                "Mismatch at byte %0d: got %h, expected %h",
                                byte_number,
                                received_bytes[
                                    readback_start + 5 + byte_number
                                ],
                                generated_byte
                            );
                        end
                    end
                end

                tests = tests + 1;

                if (mismatches == 0) begin
                    $display("PASS: All 256 returned bytes match");
                end
                else begin
                    failures = failures + 1;

                    $display(
                        "FAIL: %0d returned bytes differ",
                        mismatches
                    );
                end
            end

            // Check the two readback CRC bytes.
            tests = tests + 1;

            if (
                (received_bytes[readback_start + 261] ===
                    expected_readback_crc[15:8]) &&
                (received_bytes[readback_start + 262] ===
                    expected_readback_crc[7:0])
            ) begin
                $display(
                    "PASS: Readback CRC = %h",
                    expected_readback_crc
                );
            end
            else begin
                failures = failures + 1;

                $display(
                    "FAIL: Readback CRC got %h%h, expected %h",
                    received_bytes[readback_start + 261],
                    received_bytes[readback_start + 262],
                    expected_readback_crc
                );
            end
        end

        // ---------------------------------------------------
        // 6. Communication health
        // ---------------------------------------------------

        tests = tests + 1;

        if ((uart_error_count == 0) &&
            (response_overflow === 1'b0)) begin

            $display("PASS: No UART error or response queue overflow");
        end
        else begin
            failures = failures + 1;

            $display(
                "FAIL: UART errors=%0d, response overflow=%b",
                uart_error_count,
                response_overflow
            );
        end

        // ---------------------------------------------------
        // Results
        // ---------------------------------------------------

        $display("\n====================================");
        $display(" 256-BYTE TEST RESULTS");
        $display("====================================");

        $display("Checks completed: %0d", tests);
        $display("Failures: %0d", failures);

        if (failures == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end

    // Watchdog: stop if the testbench gets stuck.
    initial begin
        #5000000;
        $display("ERROR: Testbench watchdog timeout");
        $finish;
    end

endmodule