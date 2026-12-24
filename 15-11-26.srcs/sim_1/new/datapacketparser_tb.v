`timescale 1ns / 1ps

module data_packet_parser_tb;

    reg clk;
    reg rst;

    reg [7:0] byte_in;
    reg byte_valid;
    reg uart_error;

    wire data_packet_valid;
    wire [7:0] sequence_number;
    wire [7:0] data_length;
    wire [127:0] payload;
    wire packet_error;

    integer tests_completed;
    integer failures;
    integer valid_count;
    integer error_count;

    integer valid_before;
    integer error_before;

    reg [7:0] saved_sequence;
    reg [7:0] saved_length;
    reg [127:0] saved_payload;

    // Payload for "HELLO", padded with eleven zero bytes.
    localparam [127:0] HELLO_PAYLOAD =
        128'h48454C4C4F0000000000000000000000;

    // Payload for "A", padded with fifteen zero bytes.
    localparam [127:0] A_PAYLOAD =
        128'h41000000000000000000000000000000;

    // Sixteen payload bytes: 00, 01, 02 ... 0F.
    localparam [127:0] FULL_PAYLOAD =
        128'h000102030405060708090A0B0C0D0E0F;

    localparam [127:0] ZERO_PAYLOAD = 128'd0;

    // A shortened timeout keeps simulation quick.
    data_packet_parser #(
        .TIMEOUT_CYCLES(40)
    ) dut (
        .clk               (clk),
        .rst               (rst),
        .byte_in           (byte_in),
        .byte_valid        (byte_valid),
        .uart_error        (uart_error),
        .data_packet_valid (data_packet_valid),
        .sequence_number   (sequence_number),
        .data_length       (data_length),
        .payload           (payload),
        .packet_error      (packet_error)
    );

    // 100 MHz clock: one cycle = 10 ns.
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Count the parser's one-clock output pulses.
    // Sampling on the falling edge avoids a race with the DUT,
    // which updates its outputs on the rising edge.
    always @(negedge clk) begin
        if (rst) begin
            valid_count = 0;
            error_count = 0;
        end
        else begin
            if (data_packet_valid)
                valid_count = valid_count + 1;

            if (packet_error)
                error_count = error_count + 1;
        end
    end

    // Send one byte for one clock cycle.
    // A gap follows each byte, as with a real UART receiver.
    task send_byte;
        input [7:0] value;
        begin
            @(negedge clk);
            byte_in = value;
            byte_valid = 1'b1;

            @(negedge clk);
            byte_valid = 1'b0;

            @(negedge clk);
        end
    endtask

    // Send a complete DATA packet.
    //
    // CRC covers:
    // type + sequence + length + all 16 payload bytes.
    //
    // CRC high byte is sent before CRC low byte.
    task send_data_packet;
        input [7:0] seq_value;
        input [7:0] length_value;
        input [127:0] payload_value;
        input [15:0] crc_value;

        integer i;
        begin
            send_byte(8'hA5);
            send_byte(8'h5A);
            send_byte(8'h01);
            send_byte(seq_value);
            send_byte(length_value);

            for (i = 0; i < 16; i = i + 1)
                send_byte(payload_value[127 - i*8 -: 8]);

            send_byte(crc_value[15:8]);
            send_byte(crc_value[7:0]);
        end
    endtask

    // Record counts and outputs before a test.
    task begin_check;
        begin
            valid_before = valid_count;
            error_before = error_count;

            saved_sequence = sequence_number;
            saved_length = data_length;
            saved_payload = payload;
        end
    endtask

    // Check a packet that should be accepted.
    task expect_valid;
        input [7:0] expected_sequence;
        input [7:0] expected_length;
        input [127:0] expected_payload;
        begin
            // Allow the parser to reach CHECK and emit its pulse.
            repeat (4) @(negedge clk);
            #1;

            tests_completed = tests_completed + 1;

            if ((valid_count == valid_before + 1) &&
                (error_count == error_before) &&
                (sequence_number === expected_sequence) &&
                (data_length === expected_length) &&
                (payload === expected_payload)) begin

                $display("PASS");
            end
            else begin
                failures = failures + 1;

                $display("FAIL: valid packet result");
                $display("  Valid pulses: expected %0d, got %0d",
                         valid_before + 1, valid_count);
                $display("  Error pulses: expected %0d, got %0d",
                         error_before, error_count);
                $display("  Sequence: expected %h, got %h",
                         expected_sequence, sequence_number);
                $display("  Length: expected %h, got %h",
                         expected_length, data_length);
                $display("  Payload: expected %h, got %h",
                         expected_payload, payload);
            end
        end
    endtask

    // Check a packet that should be rejected.
    // The last accepted outputs must stay unchanged.
    task expect_error;
        begin
            repeat (4) @(negedge clk);
            #1;

            tests_completed = tests_completed + 1;

            if ((valid_count == valid_before) &&
                (error_count == error_before + 1) &&
                (sequence_number === saved_sequence) &&
                (data_length === saved_length) &&
                (payload === saved_payload)) begin

                $display("PASS");
            end
            else begin
                failures = failures + 1;

                $display("FAIL: invalid packet result");
                $display("  Valid pulses: expected %0d, got %0d",
                         valid_before, valid_count);
                $display("  Error pulses: expected %0d, got %0d",
                         error_before + 1, error_count);
                $display("  Sequence: expected %h, got %h",
                         saved_sequence, sequence_number);
                $display("  Length: expected %h, got %h",
                         saved_length, data_length);
                $display("  Payload: expected %h, got %h",
                         saved_payload, payload);
            end
        end
    endtask

    initial begin
        rst             = 1'b1;
        byte_in         = 8'd0;
        byte_valid      = 1'b0;
        uart_error      = 1'b0;

        tests_completed = 0;
        failures        = 0;
        valid_count     = 0;
        error_count     = 0;

        repeat (4) @(negedge clk);
        rst = 1'b0;
        repeat (2) @(negedge clk);

        $display("====================================");
        $display(" DATA PACKET PARSER TESTS");
        $display("====================================");

        // 1. Valid HELLO packet.
        $display("\nTEST 1: Valid HELLO packet");
        begin_check;
        send_data_packet(8'h00, 8'd5, HELLO_PAYLOAD, 16'h1B0B);
        expect_valid(8'h00, 8'd5, HELLO_PAYLOAD);

        // 2. Valid minimum length.
        $display("\nTEST 2: Valid length 1");
        begin_check;
        send_data_packet(8'h01, 8'd1, A_PAYLOAD, 16'hA9A1);
        expect_valid(8'h01, 8'd1, A_PAYLOAD);

        // 3. Valid full payload.
        $display("\nTEST 3: Valid length 16");
        begin_check;
        send_data_packet(8'h02, 8'd16, FULL_PAYLOAD, 16'hD201);
        expect_valid(8'h02, 8'd16, FULL_PAYLOAD);

        // 4. Change data but keep the original HELLO CRC.
        $display("\nTEST 4: Corrupted payload");
        begin_check;
        send_data_packet(
            8'h00,
            8'd5,
            128'h49454C4C4F0000000000000000000000,
            16'h1B0B
        );
        expect_error;

        // 5. Change the attached CRC.
        $display("\nTEST 5: Corrupted CRC");
        begin_check;
        send_data_packet(8'h00, 8'd5, HELLO_PAYLOAD, 16'h1B0A);
        expect_error;

        // 6. Change sequence number but keep the old CRC.
        $display("\nTEST 6: Corrupted sequence number");
        begin_check;
        send_data_packet(8'h01, 8'd5, HELLO_PAYLOAD, 16'h1B0B);
        expect_error;

        // 7. Length 0, with a correct CRC for that invalid packet.
        $display("\nTEST 7: Invalid length 0");
        begin_check;
        send_data_packet(8'h00, 8'd0, ZERO_PAYLOAD, 16'h6D7E);
        expect_error;

        // 8. Length 17, with a correct CRC for that invalid packet.
        $display("\nTEST 8: Invalid length 17");
        begin_check;
        send_data_packet(8'h00, 8'd17, ZERO_PAYLOAD, 16'h639D);
        expect_error;

        // 9. Incorrect packet type.
        $display("\nTEST 9: Wrong packet type");
        begin_check;
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h02);
        expect_error;

        // 10. Start a packet and stop before it is complete.
        $display("\nTEST 10: Incomplete packet timeout");
        begin_check;
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h01);
        send_byte(8'h00);

        repeat (45) @(negedge clk);
        expect_error;

        // 11. UART framing error aborts a partial packet.
        $display("\nTEST 11: UART error aborts partial packet");
        begin_check;
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h01);

        @(negedge clk);
        uart_error = 1'b1;

        @(negedge clk);
        uart_error = 1'b0;

        expect_error;

        // 12. Repeated A5 should still allow marker detection.
        $display("\nTEST 12: Marker recovery A5 A5 5A");
        begin_check;
        send_byte(8'hA5);
        send_data_packet(8'h00, 8'd5, HELLO_PAYLOAD, 16'h1B0B);
        expect_valid(8'h00, 8'd5, HELLO_PAYLOAD);

        // 13. A valid packet must still work after errors.
        $display("\nTEST 13: Valid packet after errors");
        begin_check;
        send_data_packet(8'h02, 8'd16, FULL_PAYLOAD, 16'hD201);
        expect_valid(8'h02, 8'd16, FULL_PAYLOAD);

        $display("\n====================================");
        $display(" DATA PACKET PARSER RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests_completed);
        $display("Test failures: %0d", failures);

        if (failures == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end

    // Prevent a broken testbench from running forever.
    initial begin
        #100000;
        $display("ERROR: Testbench watchdog timeout");
        $finish;
    end

endmodule