`timescale 1ns / 1ps

module tb_case1_laptop_to_fpga;

    // Accelerated UART settings for simulation.
    localparam integer CLK_FREQ = 100_000_000;
    localparam integer BAUD_RATE = 10_000_000;
    localparam integer CLKS_PER_BIT = CLK_FREQ / BAUD_RATE;

    // "Hello!" followed by ten zero-padding bytes.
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

    reg [15:0] packet_crc;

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
    // Capture responses and completion pulses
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
    // Independent CRC-16 reference calculation
    // Polynomial: 1021, initial value: FFFF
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
    // Print PASS or FAIL for a check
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
    // Send one byte over simulated UART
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
    // Verify a six-byte ACK response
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

            // ACK CRC covers status 06 and sequence.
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

            // Allow the final stop bit to finish.
            repeat (20) @(posedge clk);
            #1;
        end
    endtask

    // --------------------------------------------------
    // Main test sequence
    // --------------------------------------------------

    initial begin

        $display("CASE 1: Laptop -> FPGA, message = Hello!");

        // Reset.
        repeat (5) @(posedge clk);
        #1 rst = 0;

        repeat (10) @(posedge clk);

        // ----------------------------------------------
        // Step 1: Send START packet
        //
        // A5 5A 02 FF 00 06 CRC_H CRC_L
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
        // Step 2: Send DATA packet
        //
        // A5 5A 01 00 06 PAYLOAD[16] CRC_H CRC_L
        //
        // CRC includes all sixteen payload bytes,
        // including the ten padding bytes.
        // ----------------------------------------------

        packet_crc = crc_byte(
            crc_byte(
                crc_byte(16'hFFFF, 8'h01),
                8'h00
            ),
            8'h06
        );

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

        // ----------------------------------------------
        // Step 3: Verify transfer status
        // ----------------------------------------------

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

        // ----------------------------------------------
        // Step 4: Verify stored message bytes
        //
        // Uses the external memory read port.
        // UART readback is a separate test case.
        // ----------------------------------------------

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

        // ----------------------------------------------
        // Step 5: Check communication health
        // ----------------------------------------------

        check(
            response_count == 12,
            "Exactly two six-byte ACK responses"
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
            $fatal(1, "CASE 1 RESULT: FAIL");

        $display("CASE 1 RESULT: PASS");
        $finish;
    end

    // Watchdog prevents the simulation from hanging.
    initial begin
        #2000000;
        $fatal(1, "CASE 1 FAIL: watchdog timeout");
    end

endmodule