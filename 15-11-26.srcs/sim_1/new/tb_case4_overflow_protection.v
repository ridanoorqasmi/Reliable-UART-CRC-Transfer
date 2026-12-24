`timescale 1ns / 1ps

module tb_case4_overflow_protection;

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

    integer accepted_count = 0;
    integer write_cycles = 0;
    integer i;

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
    // Monitor responses, accepted packets and writes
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

            if (dut.accepted_valid)
                accepted_count = accepted_count + 1;

            if (dut.write_busy)
                write_cycles = write_cycles + 1;

            if (message_complete)
                completion_count = completion_count + 1;

            if (laptop_rx_error)
                uart_error_count = uart_error_count + 1;

            if (response_overflow)
                overflow_count = overflow_count + 1;
        end
    end

    // --------------------------------------------------
    // Independent CRC-16 reference calculation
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
    // Send one UART byte
    // --------------------------------------------------

    task send_uart_byte;
        input [7:0] value;

        integer bit_index;

        begin
            @(negedge clk);

            // Start bit.
            laptop_tx = 0;
            repeat (CLKS_PER_BIT) @(negedge clk);

            // Eight data bits, LSB first.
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
    // Verify ACK or NACK response
    // --------------------------------------------------

    task check_response;
        input integer first_byte;
        input [7:0] expected_status;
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
                crc_byte(16'hFFFF, expected_status),
                expected_sequence
            );

            check(
                response_count >= first_byte + 6,
                "Response received before timeout"
            );

            if (response_count >= first_byte + 6) begin
                check(
                    (response_bytes[first_byte] === 8'hA5) &&
                    (response_bytes[first_byte + 1] === 8'h5A) &&
                    (response_bytes[first_byte + 2] ===
                        expected_status) &&
                    (response_bytes[first_byte + 3] ===
                        expected_sequence) &&
                    (response_bytes[first_byte + 4] ===
                        expected_crc[15:8]) &&
                    (response_bytes[first_byte + 5] ===
                        expected_crc[7:0]),

                    "Response markers, status, sequence and CRC are correct"
                );
            end

            repeat (20) @(posedge clk);
            #1;
        end
    endtask

    // --------------------------------------------------
    // Send START with a valid CRC
    // --------------------------------------------------

    task send_start;
        input [15:0] length_value;

        reg [15:0] c;

        begin
            c = crc_byte(
                crc_byte(
                    crc_byte(
                        crc_byte(16'hFFFF, 8'h02),
                        8'hFF
                    ),
                    length_value[15:8]
                ),
                length_value[7:0]
            );

            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h02);
            send_uart_byte(8'hFF);
            send_uart_byte(length_value[15:8]);
            send_uart_byte(length_value[7:0]);
            send_uart_byte(c[15:8]);
            send_uart_byte(c[7:0]);
        end
    endtask

    // --------------------------------------------------
    // Send sequence-zero DATA with a valid CRC
    // --------------------------------------------------

    task send_data;
        input [7:0] length_value;
        input [127:0] payload_value;

        reg [15:0] c;
        integer j;

        begin
            c = crc_byte(
                crc_byte(
                    crc_byte(16'hFFFF, 8'h01),
                    8'h00
                ),
                length_value
            );

            // CRC includes all sixteen payload bytes.
            for (j = 0; j < 16; j = j + 1) begin
                c = crc_byte(
                    c,
                    payload_value[127 - j*8 -: 8]
                );
            end

            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h01);
            send_uart_byte(8'h00);
            send_uart_byte(length_value);

            for (j = 0; j < 16; j = j + 1) begin
                send_uart_byte(
                    payload_value[127 - j*8 -: 8]
                );
            end

            send_uart_byte(c[15:8]);
            send_uart_byte(c[7:0]);
        end
    endtask

    // --------------------------------------------------
    // Main test sequence
    // --------------------------------------------------

    initial begin
        $display("CASE 4: Message size and overflow protection");

        repeat (5) @(posedge clk);
        #1 rst = 0;

        repeat (10) @(posedge clk);

        // ----------------------------------------------
        // TEST A: Reject a 257-byte message
        // FPGA memory capacity is 256 bytes.
        // ----------------------------------------------

        $display(
            "TEST A: START announces 257 bytes, with valid CRC"
        );

        send_start(16'd257);

        // NACK for START uses sequence FF.
        check_response(0, 8'h15, 8'hFF);

        check(
            transfer_active === 1'b0,
            "Oversized START did not open a transfer"
        );

        check(
            message_length === 16'd0,
            "Oversized length was not accepted"
        );

        check(
            bytes_received === 16'd0,
            "Oversized START accepted no bytes"
        );

        check(
            completion_count == 0,
            "Oversized START caused no completion"
        );

        check(
            accepted_count == 0,
            "No DATA accepted after oversized START"
        );

        check(
            write_cycles == 0,
            "Oversized START caused no memory writes"
        );

        // ----------------------------------------------
        // TEST B: Open a valid six-byte transfer
        // ----------------------------------------------

        $display("TEST B: Valid START announces six bytes");

        send_start(16'd6);

        check_response(6, 8'h06, 8'hFF);

        check(
            transfer_active === 1'b1,
            "Valid START opened a transfer"
        );

        check(
            message_length === 16'd6,
            "Valid message length is six"
        );

        check(
            bytes_received === 16'd0,
            "No DATA bytes stored yet"
        );

        // ----------------------------------------------
        // TEST C: Reject seven bytes when six announced
        //
        // Payload = "Hello!?" plus padding.
        // Length seven is allowed by the DATA parser,
        // but exceeds this transfer's announced length.
        // ----------------------------------------------

        $display(
            "TEST C: DATA contains seven useful bytes, with valid CRC"
        );

        send_data(
            8'd7,
            128'h48656C6C6F213F000000000000000000
        );

        check_response(12, 8'h15, 8'h00);

        check(
            transfer_active === 1'b1,
            "Transfer remains active after size rejection"
        );

        check(
            message_length === 16'd6,
            "Announced length remains six"
        );

        check(
            bytes_received === 16'd0,
            "Oversized DATA did not increase byte count"
        );

        check(
            completion_count == 0,
            "Oversized DATA caused no completion"
        );

        check(
            accepted_count == 0,
            "Oversized DATA was not accepted"
        );

        check(
            write_cycles == 0,
            "Oversized DATA caused no memory writes"
        );

        check(
            dut.expected_sequence === 8'h00,
            "Sequence remains zero for recovery"
        );

        // ----------------------------------------------
        // TEST D: Recover with valid six-byte DATA
        // ----------------------------------------------

        $display(
            "TEST D: Corrected DATA contains six useful bytes"
        );

        send_data(8'd6, PAYLOAD);

        check_response(18, 8'h06, 8'h00);

        check(
            bytes_received === 16'd6,
            "Corrected DATA accepted six bytes"
        );

        check(
            transfer_active === 1'b0,
            "Valid transfer completed"
        );

        check(
            completion_count == 1,
            "Exactly one completion pulse"
        );

        check(
            accepted_count == 1,
            "Exactly one DATA packet accepted"
        );

        check(
            write_cycles == 6,
            "Only six memory byte writes occurred"
        );

        // Verify all six stored bytes.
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
            response_count == 24,
            "Exactly four six-byte responses received"
        );

        check(
            uart_error_count == 0,
            "No UART errors on response path"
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
            $fatal(1, "CASE 4 RESULT: FAIL");

        $display("CASE 4 RESULT: PASS");
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "CASE 4 FAIL: watchdog timeout");
    end

endmodule