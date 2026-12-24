`timescale 1ns / 1ps

module start_packet_parser_tb;

    reg clk = 0;
    reg rst = 1;

    reg [7:0] byte_in    = 0;
    reg       byte_valid = 0;
    reg       uart_error = 0;

    wire        start_valid;
    wire [15:0] message_length;
    wire        packet_error;

    integer tests  = 0;
    integer errors = 0;

    integer valid_count = 0;
    integer error_count = 0;

    integer before_valid;
    integer before_error;
    integer before_failures;

    reg [15:0] last_length = 0;

    reg previous_start_valid = 0;
    reg previous_packet_error = 0;


    // For simulation only: use a short timeout.
    // The module's normal default remains 10,000,000 cycles.
    start_packet_parser #(
        .TIMEOUT_CYCLES(40)
    ) dut (
        .clk            (clk),
        .rst            (rst),
        .byte_in        (byte_in),
        .byte_valid     (byte_valid),
        .uart_error     (uart_error),
        .start_valid    (start_valid),
        .message_length (message_length),
        .packet_error   (packet_error)
    );


    // 100 MHz simulation clock.
    always #5 clk = ~clk;


    // -----------------------------------------------
    // Monitor the parser's output pulses.
    // -----------------------------------------------
    always @(posedge clk) begin
        #1;

        if (rst) begin
            previous_start_valid = 0;
            previous_packet_error = 0;
        end
        else begin
            if (start_valid && previous_start_valid) begin
                $display("FAIL: start_valid pulse too long");
                errors = errors + 1;
            end

            if (packet_error && previous_packet_error) begin
                $display("FAIL: packet_error pulse too long");
                errors = errors + 1;
            end

            if (start_valid && packet_error) begin
                $display("FAIL: valid and error at same time");
                errors = errors + 1;
            end

            if (start_valid) begin
                valid_count = valid_count + 1;
                last_length = message_length;
            end

            if (packet_error)
                error_count = error_count + 1;

            previous_start_valid = start_valid;
            previous_packet_error = packet_error;
        end
    end


    // -----------------------------------------------
    // Send one byte to the parser.
    // A small gap represents separate UART bytes.
    // -----------------------------------------------
    task send_byte;
        input [7:0] value;

        begin
            @(negedge clk);
            byte_in    = value;
            byte_valid = 1'b1;

            @(negedge clk);
            byte_valid = 1'b0;

            repeat (3) @(negedge clk);
        end
    endtask


    // Send fields after A5 5A:
    // type, sequence, length, and CRC.
    task send_start_fields;
        input [15:0] length_value;
        input [15:0] crc_value;

        begin
            send_byte(8'h02);              // START type
            send_byte(8'hFF);              // START sequence
            send_byte(length_value[15:8]); // Length high
            send_byte(length_value[7:0]);  // Length low
            send_byte(crc_value[15:8]);    // CRC high
            send_byte(crc_value[7:0]);     // CRC low
        end
    endtask


    task send_start_packet;
        input [15:0] length_value;
        input [15:0] crc_value;

        begin
            send_byte(8'hA5);
            send_byte(8'h5A);

            send_start_fields(length_value, crc_value);
        end
    endtask


    task begin_test;
        input [8*80-1:0] description;

        begin
            $display("");
            $display("TEST: %0s", description);

            before_valid    = valid_count;
            before_error    = error_count;
            before_failures = errors;
        end
    endtask


    task end_test;
        input integer expected_valid;
        input integer expected_errors;
        input [15:0] expected_length;

        begin
            // Let the parser complete its CHECK state.
            repeat (5) @(negedge clk);

            if ((valid_count - before_valid) != expected_valid) begin
                $display(
                    "FAIL: expected %0d valid pulse(s), got %0d",
                    expected_valid,
                    valid_count - before_valid
                );

                errors = errors + 1;
            end

            if ((error_count - before_error) != expected_errors) begin
                $display(
                    "FAIL: expected %0d error pulse(s), got %0d",
                    expected_errors,
                    error_count - before_error
                );

                errors = errors + 1;
            end

            if (expected_valid == 1 &&
                last_length !== expected_length) begin

                $display(
                    "FAIL: expected length %0d, got %0d",
                    expected_length,
                    last_length
                );

                errors = errors + 1;
            end

            tests = tests + 1;

            if (errors == before_failures)
                $display("PASS");
        end
    endtask


    initial begin
        $display("====================================");
        $display(" START PACKET PARSER TESTS");
        $display("====================================");

        // Apply reset.
        repeat (5) @(negedge clk);
        rst = 0;

        repeat (5) @(negedge clk);


        // -------------------------------------------
        // Test 1: Valid message length = 5.
        // CRC of 02 FF 00 05 = F66E.
        // -------------------------------------------
        begin_test("Valid START: length 5");

        send_start_packet(16'd5, 16'hF66E);

        end_test(1, 0, 16'd5);


        // Test 2: Smallest allowed length.
        begin_test("Valid START: length 1");

        send_start_packet(16'd1, 16'hB6EA);

        end_test(1, 0, 16'd1);


        // Test 3: Largest allowed length.
        begin_test("Valid START: length 256");

        send_start_packet(16'd256, 16'h95FA);

        end_test(1, 0, 16'd256);


        // Test 4: Corrupt the CRC by one bit.
        begin_test("Wrong CRC");

        send_start_packet(16'd5, 16'hF66F);

        end_test(0, 1, 16'd0);


        // Test 5: Length zero with correct CRC.
        begin_test("Invalid length: 0");

        send_start_packet(16'd0, 16'hA6CB);

        end_test(0, 1, 16'd0);


        // Test 6: Length 257 with correct CRC.
        begin_test("Invalid length: 257");

        send_start_packet(16'd257, 16'h85DB);

        end_test(0, 1, 16'd0);


        // Test 7: Wrong packet type.
        begin_test("Wrong packet type");

        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h03);

        end_test(0, 1, 16'd0);


        // Test 8: Wrong START sequence number.
        begin_test("Wrong sequence number");

        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h02);
        send_byte(8'h00);

        end_test(0, 1, 16'd0);


        // Test 9: Incomplete frame must time out.
        begin_test("Incomplete START packet timeout");

        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h02);

        // Longer than the 40-cycle test timeout.
        repeat (50) @(negedge clk);

        end_test(0, 1, 16'd0);


        // Test 10: UART framing error during a frame.
        begin_test("UART error aborts partial frame");

        send_byte(8'hA5);
        send_byte(8'h5A);

        @(negedge clk);
        uart_error = 1'b1;

        @(negedge clk);
        uart_error = 1'b0;

        end_test(0, 1, 16'd0);


        // Test 11: Repeated A5 can begin a new marker.
        begin_test("Marker recovery: A5 A5 5A");

        send_byte(8'hA5);
        send_byte(8'hA5);
        send_byte(8'h5A);

        send_start_fields(16'd5, 16'hF66E);

        end_test(1, 0, 16'd5);


        // Test 12: A valid frame after previous errors.
        begin_test("Valid START after errors");

        send_start_packet(16'd5, 16'hF66E);

        end_test(1, 0, 16'd5);


        $display("");
        $display("====================================");
        $display(" START PACKET PARSER RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests);
        $display("Test failures: %0d", errors);

        if (errors == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end


    // Stop the simulation if something gets stuck.
    initial begin
        #100_000;
        $display("FAIL: simulation timeout");
        $finish;
    end

endmodule