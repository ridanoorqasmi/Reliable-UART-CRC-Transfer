`timescale 1ns / 1ps

module reliable_receiver_tb;

    // Accelerated UART settings for simulation.
    localparam integer CLK_FREQ       = 1_000_000;
    localparam integer BAUD_RATE      = 100_000;
    localparam integer CLKS_PER_BIT   = CLK_FREQ / BAUD_RATE;
    localparam integer TIMEOUT_CYCLES = 1000;

    reg clk;
    reg rst;

    // Simulated laptop TX -> FPGA RX.
    reg laptop_tx;

    // FPGA TX -> simulated laptop RX.
    wire fpga_tx;

    // Message memory read interface.
    reg [7:0] read_address;
    wire [7:0] read_data;

    // Receiver status.
    wire        transfer_active;
    wire        message_complete;
    wire [15:0] message_length;
    wire [15:0] bytes_received;
    wire        response_overflow;

    // Simulated laptop receiver outputs.
    wire [7:0] laptop_rx_data;
    wire       laptop_rx_done;
    wire       laptop_rx_busy;
    wire       laptop_rx_error;

    // Captured FPGA response bytes.
    reg [7:0] response_bytes [0:127];

    integer response_count;
    integer uart_error_count;
    integer complete_count;

    integer response_start;
    integer tests;
    integer failures;

    // Payloads padded to 16 bytes.
    localparam [127:0] ABC_PAYLOAD =
        128'h41424300000000000000000000000000;

    localparam [127:0] DE_PAYLOAD =
        128'h44450000000000000000000000000000;

    // -------------------------------------------------------
    // Clock
    // -------------------------------------------------------

    initial clk = 1'b0;

    always #5 clk = ~clk;

    // -------------------------------------------------------
    // FPGA receiver under test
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
    // UART receiver representing the laptop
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
    // Capture response bytes and completion pulses
    // -------------------------------------------------------

    always @(negedge clk) begin
        if (rst) begin
            response_count   = 0;
            uart_error_count = 0;
            complete_count   = 0;
        end
        else begin
            if (laptop_rx_done) begin
                if (response_count < 128) begin
                    response_bytes[response_count] =
                        laptop_rx_data;

                    response_count = response_count + 1;
                end
                else begin
                    $display(
                        "ERROR: Response capture buffer is full"
                    );
                end
            end

            if (laptop_rx_error)
                uart_error_count = uart_error_count + 1;

            if (message_complete)
                complete_count = complete_count + 1;
        end
    end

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
    // Send START for a five-byte message
    // -------------------------------------------------------

    task send_start_5;
        begin
            // CRC over 02 FF 00 05 = F66E.
            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);
            send_uart_byte(8'h02);
            send_uart_byte(8'hFF);
            send_uart_byte(8'h00);
            send_uart_byte(8'h05);
            send_uart_byte(8'hF6);
            send_uart_byte(8'h6E);
        end
    endtask

    // -------------------------------------------------------
    // Send a DATA packet
    // -------------------------------------------------------

    task send_data_packet;
        input [7:0]   seq_value;
        input [7:0]   length_value;
        input [127:0] payload_value;
        input [15:0]  crc_value;

        integer i;

        begin
            send_uart_byte(8'hA5);
            send_uart_byte(8'h5A);

            send_uart_byte(8'h01);
            send_uart_byte(seq_value);
            send_uart_byte(length_value);

            for (i = 0; i < 16; i = i + 1)
                send_uart_byte(
                    payload_value[127 - i*8 -: 8]
                );

            send_uart_byte(crc_value[15:8]);
            send_uart_byte(crc_value[7:0]);
        end
    endtask

    // -------------------------------------------------------
    // Send a readback request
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
    // Check one six-byte ACK/NACK response
    // -------------------------------------------------------

    task check_response;
        input [7:0]  expected_status;
        input [7:0]  expected_sequence;
        input [15:0] expected_crc;

        integer wait_cycles;

        begin
            wait_cycles = 0;

            while ((response_count < response_start + 6) &&
                   (wait_cycles < 3000)) begin

                @(posedge clk);
                #1;

                wait_cycles = wait_cycles + 1;
            end

            tests = tests + 1;

            if (response_count < response_start + 6) begin
                failures = failures + 1;

                $display(
                    "FAIL: Timed out waiting for response"
                );

                $display(
                    "  Received %0d of 6 bytes",
                    response_count - response_start
                );
            end

            else if (
                (response_bytes[response_start]     === 8'hA5) &&
                (response_bytes[response_start + 1] === 8'h5A) &&
                (response_bytes[response_start + 2] === expected_status) &&
                (response_bytes[response_start + 3] === expected_sequence) &&
                (response_bytes[response_start + 4] === expected_crc[15:8]) &&
                (response_bytes[response_start + 5] === expected_crc[7:0])
            ) begin
                $display(
                    "PASS: Response %h %h %h %h %h %h",
                    response_bytes[response_start],
                    response_bytes[response_start + 1],
                    response_bytes[response_start + 2],
                    response_bytes[response_start + 3],
                    response_bytes[response_start + 4],
                    response_bytes[response_start + 5]
                );
            end

            else begin
                failures = failures + 1;

                $display("FAIL: Incorrect response");

                $display(
                    "  Expected: A5 5A %h %h %h %h",
                    expected_status,
                    expected_sequence,
                    expected_crc[15:8],
                    expected_crc[7:0]
                );

                $display(
                    "  Received: %h %h %h %h %h %h",
                    response_bytes[response_start],
                    response_bytes[response_start + 1],
                    response_bytes[response_start + 2],
                    response_bytes[response_start + 3],
                    response_bytes[response_start + 4],
                    response_bytes[response_start + 5]
                );
            end

            // Allow the final UART stop bit to finish.
            repeat (20) @(negedge clk);
        end
    endtask

    // -------------------------------------------------------
    // Check the ABCDE readback frame
    // -------------------------------------------------------

    task check_abcde_readback;
        integer wait_cycles;

        begin
            wait_cycles = 0;

            // Expected 12-byte frame:
            // A5 5A 03 00 05 41 42 43 44 45 1F 13

            while ((response_count < response_start + 12) &&
                   (wait_cycles < 5000)) begin

                @(posedge clk);
                #1;

                wait_cycles = wait_cycles + 1;
            end

            tests = tests + 1;

            if (response_count < response_start + 12) begin
                failures = failures + 1;

                $display("FAIL: Readback timed out");

                $display(
                    "  Received %0d of 12 bytes",
                    response_count - response_start
                );
            end

            else if (
                (response_bytes[response_start]      === 8'hA5) &&
                (response_bytes[response_start + 1]  === 8'h5A) &&
                (response_bytes[response_start + 2]  === 8'h03) &&
                (response_bytes[response_start + 3]  === 8'h00) &&
                (response_bytes[response_start + 4]  === 8'h05) &&
                (response_bytes[response_start + 5]  === 8'h41) &&
                (response_bytes[response_start + 6]  === 8'h42) &&
                (response_bytes[response_start + 7]  === 8'h43) &&
                (response_bytes[response_start + 8]  === 8'h44) &&
                (response_bytes[response_start + 9]  === 8'h45) &&
                (response_bytes[response_start + 10] === 8'h1F) &&
                (response_bytes[response_start + 11] === 8'h13)
            ) begin
                $display(
                    "PASS: Readback contains ABCDE and correct CRC"
                );
            end

            else begin
                failures = failures + 1;

                $display("FAIL: Incorrect readback frame");

                $display(
                    "Expected: A5 5A 03 00 05 41 42 43 44 45 1F 13"
                );

                $display(
                    "Received: %h %h %h %h %h %h %h %h %h %h %h %h",
                    response_bytes[response_start],
                    response_bytes[response_start + 1],
                    response_bytes[response_start + 2],
                    response_bytes[response_start + 3],
                    response_bytes[response_start + 4],
                    response_bytes[response_start + 5],
                    response_bytes[response_start + 6],
                    response_bytes[response_start + 7],
                    response_bytes[response_start + 8],
                    response_bytes[response_start + 9],
                    response_bytes[response_start + 10],
                    response_bytes[response_start + 11]
                );
            end

            // Allow the final UART stop bit to finish.
            repeat (40) @(negedge clk);
        end
    endtask

    // -------------------------------------------------------
    // Check transfer status
    // -------------------------------------------------------

    task check_status;
        input expected_active;
        input [15:0] expected_received;
        input integer expected_completions;

        begin
            #1;

            tests = tests + 1;

            if ((transfer_active === expected_active) &&
                (bytes_received === expected_received) &&
                (complete_count == expected_completions)) begin

                $display("PASS: Transfer status");
            end

            else begin
                failures = failures + 1;

                $display("FAIL: Transfer status");

                $display(
                    "  Active: got %b, expected %b",
                    transfer_active,
                    expected_active
                );

                $display(
                    "  Bytes: got %0d, expected %0d",
                    bytes_received,
                    expected_received
                );

                $display(
                    "  Completion pulses: got %0d, expected %0d",
                    complete_count,
                    expected_completions
                );
            end
        end
    endtask

    // -------------------------------------------------------
    // Check one stored message byte
    // -------------------------------------------------------

    task check_memory_byte;
        input [7:0] address;
        input [7:0] expected_value;

        begin
            read_address = address;
            #1;

            tests = tests + 1;

            if (read_data === expected_value) begin
                $display(
                    "PASS: Memory[%0d] = %h",
                    address,
                    read_data
                );
            end

            else begin
                failures = failures + 1;

                $display(
                    "FAIL: Memory[%0d] = %h, expected %h",
                    address,
                    read_data,
                    expected_value
                );
            end
        end
    endtask

    // -------------------------------------------------------
    // Main test sequence
    // -------------------------------------------------------

    initial begin
        rst = 1'b1;

        laptop_tx = 1'b1;
        read_address = 8'd0;

        response_count = 0;
        uart_error_count = 0;
        complete_count = 0;

        response_start = 0;
        tests = 0;
        failures = 0;

        repeat (5) @(negedge clk);
        rst = 1'b0;

        repeat (10) @(negedge clk);

        $display("====================================");
        $display(" RELIABLE RECEIVER INTEGRATION TEST");
        $display("====================================");

        // ---------------------------------------------------
        // 1. Valid START
        // ---------------------------------------------------

        $display("\nTEST: Valid START");

        response_start = response_count;
        send_start_5;

        check_response(8'h06, 8'hFF, 16'hA959);
        check_status(1'b1, 16'd0, 0);

        tests = tests + 1;

        if (message_length === 16'd5) begin
            $display("PASS: Announced message length = 5");
        end
        else begin
            failures = failures + 1;

            $display(
                "FAIL: Message length = %0d, expected 5",
                message_length
            );
        end

        // ---------------------------------------------------
        // 2. Repeat START
        // ---------------------------------------------------

        $display("\nTEST: Repeated START");

        response_start = response_count;
        send_start_5;

        check_response(8'h06, 8'hFF, 16'hA959);
        check_status(1'b1, 16'd0, 0);

        // ---------------------------------------------------
        // 3. Accept first DATA packet
        // ---------------------------------------------------

        $display("\nTEST: Accept DATA packet 0");

        response_start = response_count;

        send_data_packet(
            8'h00,
            8'd3,
            ABC_PAYLOAD,
            16'hB998
        );

        check_response(8'h06, 8'h00, 16'hB7A9);
        check_status(1'b1, 16'd3, 0);

        // ---------------------------------------------------
        // 4. Retry first DATA packet
        // ---------------------------------------------------

        $display("\nTEST: Retry DATA packet 0");

        response_start = response_count;

        send_data_packet(
            8'h00,
            8'd3,
            ABC_PAYLOAD,
            16'hB998
        );

        check_response(8'h06, 8'h00, 16'hB7A9);
        check_status(1'b1, 16'd3, 0);

        // ---------------------------------------------------
        // 5. Reject corrupted DATA packet
        // ---------------------------------------------------

        $display("\nTEST: Reject corrupted DATA packet");

        response_start = response_count;

        send_data_packet(
            8'h01,
            8'd2,
            DE_PAYLOAD,
            16'hAF37
        );

        // Correct packet CRC is AF36.
        check_response(8'h15, 8'h01, 16'hF1A8);
        check_status(1'b1, 16'd3, 0);

        // ---------------------------------------------------
        // 6. Accept corrected final packet
        // ---------------------------------------------------

        $display("\nTEST: Accept corrected final DATA packet");

        response_start = response_count;

        send_data_packet(
            8'h01,
            8'd2,
            DE_PAYLOAD,
            16'hAF36
        );

        check_response(8'h06, 8'h01, 16'hA788);
        check_status(1'b0, 16'd5, 1);

        // ---------------------------------------------------
        // 7. Check stored message
        // ---------------------------------------------------

        $display("\nTEST: Read stored message ABCDE");

        check_memory_byte(8'd0, 8'h41); // A
        check_memory_byte(8'd1, 8'h42); // B
        check_memory_byte(8'd2, 8'h43); // C
        check_memory_byte(8'd3, 8'h44); // D
        check_memory_byte(8'd4, 8'h45); // E

        // ---------------------------------------------------
        // 8. Retry final packet
        // ---------------------------------------------------

        $display("\nTEST: Retry final packet after completion");

        response_start = response_count;

        send_data_packet(
            8'h01,
            8'd2,
            DE_PAYLOAD,
            16'hAF36
        );

        check_response(8'h06, 8'h01, 16'hA788);
        check_status(1'b0, 16'd5, 1);

        // ---------------------------------------------------
        // 9. Readback
        // ---------------------------------------------------

        $display("\nTEST: Read back completed message");

        response_start = response_count;

        send_readback_request;
        check_abcde_readback;

        // ---------------------------------------------------
        // 10. Repeated readback
        // ---------------------------------------------------

        $display("\nTEST: Repeat readback request");

        response_start = response_count;

        send_readback_request;
        check_abcde_readback;

        check_status(1'b0, 16'd5, 1);

        // ---------------------------------------------------
        // 11. Reset during an incomplete transfer
        // ---------------------------------------------------

        $display("\nTEST: Reset during incomplete transfer");

        // Start a new five-byte message.
        response_start = response_count;
        send_start_5;

        check_response(8'h06, 8'hFF, 16'hA959);

        // Send the first three bytes.
        response_start = response_count;

        send_data_packet(
            8'h00,
            8'd3,
            ABC_PAYLOAD,
            16'hB998
        );

        check_response(8'h06, 8'h00, 16'hB7A9);

        // Three of five bytes received.
        // One earlier transfer has completed.
        check_status(1'b1, 16'd3, 1);

        // Assert and release reset away from the sampling edge.
        @(posedge clk);
        #1 rst = 1'b1;

        repeat (5) @(posedge clk);

        #1 rst = 1'b0;

        repeat (10) @(negedge clk);

        // Reset also clears the testbench's completion count.
        check_status(1'b0, 16'd0, 0);

        // ---------------------------------------------------
        // 12. DATA after reset without START
        // ---------------------------------------------------

        $display("\nTEST: DATA after reset without START");

        response_start = response_count;

        send_data_packet(
            8'h00,
            8'd3,
            ABC_PAYLOAD,
            16'hB998
        );

        // NACK 00 -> CRC E189.
        check_response(8'h15, 8'h00, 16'hE189);
        check_status(1'b0, 16'd0, 0);

        // ---------------------------------------------------
        // 13. New START after reset
        // ---------------------------------------------------

        $display("\nTEST: New START after reset");

        response_start = response_count;
        send_start_5;

        check_response(8'h06, 8'hFF, 16'hA959);
        check_status(1'b1, 16'd0, 0);

        // ---------------------------------------------------
        // 14. Communication health
        // ---------------------------------------------------

        $display("\nTEST: UART errors and response queue");

        tests = tests + 1;

        if ((uart_error_count == 0) &&
            (response_overflow === 1'b0)) begin

            $display(
                "PASS: No response UART error or queue overflow"
            );
        end
        else begin
            failures = failures + 1;

            $display(
                "FAIL: UART errors = %0d, queue overflow = %b",
                uart_error_count,
                response_overflow
            );
        end

        // ---------------------------------------------------
        // Final result
        // ---------------------------------------------------

        $display("\n====================================");
        $display(" INTEGRATION TEST RESULTS");
        $display("====================================");

        $display("Checks completed: %0d", tests);
        $display("Failures: %0d", failures);

        if (failures == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end

    // Stop if the testbench takes unexpectedly long.
    initial begin
        #2000000;

        $display("ERROR: Testbench watchdog timeout");
        $finish;
    end

endmodule