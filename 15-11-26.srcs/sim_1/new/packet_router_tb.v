`timescale 1ns / 1ps

module packet_router_tb;

    reg clk;
    reg rst;

    // Simulated outputs from uart_rx.
    reg [7:0] rx_data;
    reg       rx_done;
    reg       rx_error;

    // Router -> START parser.
    wire [7:0] start_byte;
    wire       start_byte_valid;
    wire       start_uart_error;

    // Router -> DATA parser.
    wire [7:0] data_byte;
    wire       data_byte_valid;
    wire       data_uart_error;

    // START parser outputs.
    wire        start_valid;
    wire [15:0] message_length;
    wire        start_packet_error;

    // DATA parser outputs.
    wire         data_packet_valid;
    wire [7:0]   sequence_number;
    wire [7:0]   data_length;
    wire [127:0] payload;
    wire         data_packet_error;

    // Router output.
    wire router_error;

    integer start_count;
    integer start_error_count;
    integer data_count;
    integer data_error_count;
    integer router_error_count;

    integer before_start;
    integer before_start_error;
    integer before_data;
    integer before_data_error;
    integer before_router_error;

    integer tests_completed;
    integer failures;

    localparam [127:0] HELLO_PAYLOAD =
        128'h48454C4C4F0000000000000000000000;

    // 100 MHz clock.
    initial clk = 1'b0;
    always #5 clk = ~clk;

    packet_router #(
        .TIMEOUT_CYCLES(80)
    ) router (
        .clk                (clk),
        .rst                (rst),

        .rx_data            (rx_data),
        .rx_done            (rx_done),
        .rx_error           (rx_error),

        .start_byte         (start_byte),
        .start_byte_valid   (start_byte_valid),
        .start_uart_error   (start_uart_error),

        .data_byte          (data_byte),
        .data_byte_valid    (data_byte_valid),
        .data_uart_error    (data_uart_error),

        .start_valid        (start_valid),
        .start_packet_error (start_packet_error),

        .data_packet_valid  (data_packet_valid),
        .data_packet_error  (data_packet_error),

        .router_error       (router_error)
    );

    start_packet_parser #(
        .TIMEOUT_CYCLES(80)
    ) start_parser (
        .clk            (clk),
        .rst            (rst),

        .byte_in        (start_byte),
        .byte_valid     (start_byte_valid),
        .uart_error     (start_uart_error),

        .start_valid    (start_valid),
        .message_length (message_length),
        .packet_error   (start_packet_error)
    );

    data_packet_parser #(
        .TIMEOUT_CYCLES(80)
    ) data_parser (
        .clk               (clk),
        .rst               (rst),

        .byte_in           (data_byte),
        .byte_valid        (data_byte_valid),
        .uart_error        (data_uart_error),

        .data_packet_valid (data_packet_valid),
        .sequence_number   (sequence_number),
        .data_length       (data_length),
        .payload           (payload),
        .packet_error      (data_packet_error)
    );

    // Count output pulses on the falling clock edge.
    always @(negedge clk) begin
        if (rst) begin
            start_count        = 0;
            start_error_count  = 0;
            data_count         = 0;
            data_error_count   = 0;
            router_error_count = 0;
        end
        else begin
            if (start_valid)
                start_count = start_count + 1;

            if (start_packet_error)
                start_error_count = start_error_count + 1;

            if (data_packet_valid)
                data_count = data_count + 1;

            if (data_packet_error)
                data_error_count = data_error_count + 1;

            if (router_error)
                router_error_count = router_error_count + 1;
        end
    end

    // Send a byte as though uart_rx had completed reception.
    //
    // The gap is shorter than real UART timing, but long enough
    // for the router to replay the three-byte header.
    task send_byte;
        input [7:0] value;
        begin
            @(negedge clk);
            rx_data = value;
            rx_done = 1'b1;

            @(negedge clk);
            rx_done = 1'b0;

            repeat (8) @(negedge clk);
        end
    endtask

    // START packet for a 5-byte message.
    // CRC over 02 FF 00 05 = F66E.
    task send_start_5;
        begin
            send_byte(8'hA5);
            send_byte(8'h5A);
            send_byte(8'h02);
            send_byte(8'hFF);
            send_byte(8'h00);
            send_byte(8'h05);
            send_byte(8'hF6);
            send_byte(8'h6E);
        end
    endtask

    // DATA packet for HELLO.
    // CRC over type, sequence, length and 16 payload bytes = 1B0B.
    task send_hello;
        input [15:0] crc_value;
        integer i;
        begin
            send_byte(8'hA5);
            send_byte(8'h5A);
            send_byte(8'h01);
            send_byte(8'h00);
            send_byte(8'h05);

            for (i = 0; i < 16; i = i + 1)
                send_byte(HELLO_PAYLOAD[127 - i*8 -: 8]);

            send_byte(crc_value[15:8]);
            send_byte(crc_value[7:0]);
        end
    endtask

    // Save the counters before each test.
    task save_counts;
        begin
            #1;
            before_start        = start_count;
            before_start_error  = start_error_count;
            before_data         = data_count;
            before_data_error   = data_error_count;
            before_router_error = router_error_count;
        end
    endtask

    // Compare actual new pulses with expected new pulses.
    task check_counts;
        input integer expected_start;
        input integer expected_start_error;
        input integer expected_data;
        input integer expected_data_error;
        input integer expected_router_error;

        begin
            // Allow signals to propagate through router and parser.
            repeat (6) @(negedge clk);
            #1;

            tests_completed = tests_completed + 1;

            if (((start_count - before_start) == expected_start) &&
                ((start_error_count - before_start_error) ==
                    expected_start_error) &&
                ((data_count - before_data) == expected_data) &&
                ((data_error_count - before_data_error) ==
                    expected_data_error) &&
                ((router_error_count - before_router_error) ==
                    expected_router_error)) begin

                $display("PASS");
            end
            else begin
                failures = failures + 1;

                $display("FAIL: unexpected pulse counts");
                $display("  START valid: expected %0d, got %0d",
                    expected_start, start_count - before_start);
                $display("  START error: expected %0d, got %0d",
                    expected_start_error,
                    start_error_count - before_start_error);
                $display("  DATA valid: expected %0d, got %0d",
                    expected_data, data_count - before_data);
                $display("  DATA error: expected %0d, got %0d",
                    expected_data_error,
                    data_error_count - before_data_error);
                $display("  Router error: expected %0d, got %0d",
                    expected_router_error,
                    router_error_count - before_router_error);
            end
        end
    endtask

    initial begin
        rst = 1'b1;

        rx_data  = 8'd0;
        rx_done  = 1'b0;
        rx_error = 1'b0;

        tests_completed = 0;
        failures = 0;

        start_count        = 0;
        start_error_count  = 0;
        data_count         = 0;
        data_error_count   = 0;
        router_error_count = 0;

        repeat (4) @(negedge clk);
        rst = 1'b0;

        repeat (3) @(negedge clk);

        $display("====================================");
        $display(" PACKET ROUTER INTEGRATION TESTS");
        $display("====================================");

        // Test 1: START reaches only the START parser.
        $display("\nTEST 1: Route valid START packet");
        save_counts;
        send_start_5;
        check_counts(1, 0, 0, 0, 0);

        if (message_length !== 16'd5) begin
            failures = failures + 1;
            $display("FAIL: Expected message_length = 5, got %0d",
                     message_length);
        end

        // Test 2: DATA reaches only the DATA parser.
        $display("\nTEST 2: Route valid DATA packet");
        save_counts;
        send_hello(16'h1B0B);
        check_counts(0, 0, 1, 0, 0);

        if ((sequence_number !== 8'h00) ||
            (data_length !== 8'd5) ||
            (payload !== HELLO_PAYLOAD)) begin

            failures = failures + 1;
            $display("FAIL: DATA output contents incorrect");
            $display("  Sequence = %h", sequence_number);
            $display("  Length   = %h", data_length);
            $display("  Payload  = %h", payload);
        end

        // Test 3: The DATA parser rejects an incorrect CRC.
        $display("\nTEST 3: Corrupted DATA CRC");
        save_counts;
        send_hello(16'h1B0A);
        check_counts(0, 0, 0, 1, 0);

        // Test 4: Unknown type is rejected by the router.
        $display("\nTEST 4: Unknown packet type");
        save_counts;
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h03);
        check_counts(0, 0, 0, 0, 1);

        // Test 5: A partial header times out in the router.
        $display("\nTEST 5: Header timeout");
        save_counts;
        send_byte(8'hA5);
        repeat (90) @(negedge clk);
        check_counts(0, 0, 0, 0, 1);

        // Test 6: UART error while router is detecting header.
        $display("\nTEST 6: UART error during header");
        save_counts;
        send_byte(8'hA5);

        @(negedge clk);
        rx_error = 1'b1;

        @(negedge clk);
        rx_error = 1'b0;

        check_counts(0, 0, 0, 0, 1);

        // Test 7: UART error reaches the selected DATA parser.
        $display("\nTEST 7: UART error during DATA packet");
        save_counts;
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'h01);
        send_byte(8'h00);

        @(negedge clk);
        rx_error = 1'b1;

        @(negedge clk);
        rx_error = 1'b0;

        check_counts(0, 0, 0, 1, 0);

        // Test 8: A valid packet still works after errors.
        $display("\nTEST 8: Valid START after errors");
        save_counts;
        send_start_5;
        check_counts(1, 0, 0, 0, 0);

        if (message_length !== 16'd5) begin
            failures = failures + 1;
            $display("FAIL: START length incorrect after recovery");
        end

        $display("\n====================================");
        $display(" PACKET ROUTER TEST RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests_completed);
        $display("Failures: %0d", failures);

        if (failures == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end

    // Stop the simulation if something gets stuck.
    initial begin
        #200000;
        $display("ERROR: Testbench watchdog timeout");
        $finish;
    end

endmodule