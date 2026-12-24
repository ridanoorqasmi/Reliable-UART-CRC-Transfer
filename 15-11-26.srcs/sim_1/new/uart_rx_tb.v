`timescale 1ns / 1ps

module uart_rx_tb;

    localparam integer CLK_FREQ   = 100_000_000;
    localparam integer BAUD_RATE  = 115200;
    localparam integer CLK_PERIOD = 10;

    localparam integer BIT_TIME =
        (CLK_FREQ / BAUD_RATE) * CLK_PERIOD;

    reg clk = 0;
    reg rst = 1;
    reg rx  = 1;

    wire [7:0] rx_data;
    wire       rx_done;
    wire       rx_busy;
    wire       rx_error;

    integer errors         = 0;
    integer tests          = 0;
    integer received_count = 0;
    integer framing_count  = 0;
    integer expected_count = 0;

    integer case_errors;
    integer case_received;
    integer case_framing;

    reg previous_done  = 0;
    reg previous_error = 0;

    reg [7:0] expected_bytes [0:31];

    uart_rx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE)
    ) dut (
        .clk      (clk),
        .rst      (rst),
        .rx       (rx),
        .rx_data  (rx_data),
        .rx_done  (rx_done),
        .rx_busy  (rx_busy),
        .rx_error (rx_error)
    );

    always #(CLK_PERIOD / 2) clk = ~clk;


    // -----------------------------------------------
    // Monitor every output notification.
    // Check byte values and one-clock pulse widths.
    // -----------------------------------------------
    always @(posedge clk) begin
        #1;

        if (rst) begin
            previous_done  = 0;
            previous_error = 0;

            if (rx_done !== 1'b0 ||
                rx_error !== 1'b0 ||
                rx_busy !== 1'b0 ||
                rx_data !== 8'h00) begin
                $display("FAIL: incorrect reset outputs");
                errors = errors + 1;
            end
        end
        else begin
            if (rx_done && previous_done) begin
                $display("FAIL: rx_done longer than one clock");
                errors = errors + 1;
            end

            if (rx_error && previous_error) begin
                $display("FAIL: rx_error longer than one clock");
                errors = errors + 1;
            end

            if (rx_done && rx_error) begin
                $display("FAIL: byte accepted and rejected together");
                errors = errors + 1;
            end

            if (rx_done) begin
                if (received_count >= expected_count) begin
                    $display(
                        "FAIL: unexpected byte %02h",
                        rx_data
                    );
                    errors = errors + 1;
                end
                else if (rx_data !==
                         expected_bytes[received_count]) begin
                    $display(
                        "FAIL: expected %02h, received %02h",
                        expected_bytes[received_count],
                        rx_data
                    );
                    errors = errors + 1;
                end

                received_count = received_count + 1;
            end

            if (rx_error)
                framing_count = framing_count + 1;

            previous_done  = rx_done;
            previous_error = rx_error;
        end
    end


    // Register the next byte that should be accepted.
    task expect_byte;
        input [7:0] value;

        begin
            expected_bytes[expected_count] = value;
            expected_count = expected_count + 1;
        end
    endtask


    // -----------------------------------------------
    // Independent UART stimulus generator.
    // stop_value = 0 deliberately makes a bad frame.
    // period_ns allows transmitter-speed variations.
    // -----------------------------------------------
    task send_frame;
        input [7:0] value;
        input       stop_value;
        input integer period_ns;

        integer i;

        begin
            rx = 1'b0;
            #(period_ns);

            for (i = 0; i < 8; i = i + 1) begin
                rx = value[i];
                #(period_ns);
            end

            rx = stop_value;
            #(period_ns);

            rx = 1'b1;
        end
    endtask


    task begin_case;
        input [8*80-1:0] description;

        begin
            $display("");
            $display("TEST: %0s", description);

            case_errors   = errors;
            case_received = received_count;
            case_framing  = framing_count;
        end
    endtask


    task end_case;
        input integer wanted_bytes;
        input integer wanted_errors;

        begin
            // Allow synchronizer/controller updates to settle.
            #(20 * CLK_PERIOD);

            if ((received_count - case_received) !=
                wanted_bytes) begin
                $display(
                    "FAIL: expected %0d accepted bytes, got %0d",
                    wanted_bytes,
                    received_count - case_received
                );
                errors = errors + 1;
            end

            if ((framing_count - case_framing) !=
                wanted_errors) begin
                $display(
                    "FAIL: expected %0d framing errors, got %0d",
                    wanted_errors,
                    framing_count - case_framing
                );
                errors = errors + 1;
            end

            if (rx_busy !== 1'b0) begin
                $display("FAIL: receiver did not return to idle");
                errors = errors + 1;
            end

            tests = tests + 1;

            if (errors == case_errors)
                $display("PASS");
        end
    endtask


    task normal_byte;
        input [7:0] value;

        begin
            begin_case("Normal byte");
            expect_byte(value);
            send_frame(value, 1'b1, BIT_TIME);
            end_case(1, 0);
        end
    endtask


    initial begin
        $display("====================================");
        $display(" UART RECEIVER TESTS");
        $display("====================================");

        repeat (5) @(negedge clk);
        rst = 1'b0;

        // Offset stimulus from clock edges.
        #137;

        // Tests 1-6: normal data patterns.
        normal_byte(8'h41);
        normal_byte(8'h00);
        normal_byte(8'hFF);
        normal_byte(8'h55);
        normal_byte(8'hAA);
        normal_byte(8'h81);

        // Test 7: two frames with no extra idle gap.
        begin_case("Consecutive frames with one stop bit");

        expect_byte(8'h12);
        expect_byte(8'hE7);

        send_frame(8'h12, 1'b1, BIT_TIME);
        send_frame(8'hE7, 1'b1, BIT_TIME);

        end_case(2, 0);

        // Test 8: short low pulse must not become a byte.
        begin_case("False start pulse");

        rx = 1'b0;
        #(BIT_TIME / 4);
        rx = 1'b1;

        #(2 * BIT_TIME);

        end_case(0, 0);

        // Test 9: stop bit is deliberately low.
        begin_case("Invalid stop bit");

        send_frame(8'h33, 1'b0, BIT_TIME);
        #(2 * BIT_TIME);

        // Invalid frame must preserve the last valid byte.
        if (rx_data !== 8'hE7) begin
            $display("FAIL: invalid frame changed rx_data");
            errors = errors + 1;
        end

        end_case(0, 1);

        // Test 10: prolonged low input.
        // Expect one framing error, not repeated errors.
        begin_case("Stuck-low input and recovery");

        rx = 1'b0;
        #(20 * BIT_TIME);

        rx = 1'b1;
        #(2 * BIT_TIME);

        end_case(0, 1);

        // Test 11: abort an incoming frame using reset.
        begin_case("Reset during reception");

        rx = 1'b0;
        #(3 * BIT_TIME);

        @(negedge clk);
        rst = 1'b1;

        // External sender aborts and restores idle.
        rx = 1'b1;

        repeat (5) @(negedge clk);
        rst = 1'b0;

        #(12 * BIT_TIME);

        end_case(0, 0);

        // Test 12: receive normally after reset.
        begin_case("Valid byte after reset");

        expect_byte(8'h3C);
        send_frame(8'h3C, 1'b1, BIT_TIME);

        end_case(1, 0);

        // Test 13: incoming bit periods are 2% shorter.
        begin_case("Incoming bit period 2 percent shorter");

        expect_byte(8'h96);
        send_frame(
            8'h96,
            1'b1,
            (BIT_TIME * 98) / 100
        );

        #(2 * BIT_TIME);

        end_case(1, 0);

        // Test 14: incoming bit periods are 2% longer.
        begin_case("Incoming bit period 2 percent longer");

        expect_byte(8'h69);
        send_frame(
            8'h69,
            1'b1,
            (BIT_TIME * 102) / 100
        );

        end_case(1, 0);

        // Final consistency check.
        if (received_count != expected_count) begin
            $display("FAIL: final accepted-byte count mismatch");
            errors = errors + 1;
        end

        $display("");
        $display("====================================");
        $display(" UART RECEIVER TEST RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests);
        $display("Valid bytes received: %0d", received_count);
        $display("Expected framing errors: 2");
        $display("Observed framing errors: %0d", framing_count);
        $display("Test failures: %0d", errors);

        if (errors == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end


    // Watchdog.
    initial begin
        #3_000_000;
        $display("FAIL: simulation timeout");
        $finish;
    end

endmodule