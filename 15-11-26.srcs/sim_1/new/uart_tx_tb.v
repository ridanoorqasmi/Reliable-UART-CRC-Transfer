`timescale 1ns / 1ps

module uart_tx_tb;

    localparam integer CLK_FREQ   = 100_000_000;
    localparam integer BAUD_RATE  = 115200;
    localparam integer CLK_PERIOD = 10;

    localparam integer CLKS_PER_BIT =
        CLK_FREQ / BAUD_RATE;

    localparam integer BIT_TIME =
        CLKS_PER_BIT * CLK_PERIOD;

    reg       clk      = 0;
    reg       rst      = 1;
    reg       tx_start = 0;
    reg [7:0] tx_data  = 0;

    wire tx;
    wire tx_busy;
    wire tx_done;

    integer errors = 0;
    integer tests  = 0;
    integer errors_before_reset;

    uart_tx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE)
    ) dut (
        .clk      (clk),
        .rst      (rst),
        .tx_start (tx_start),
        .tx_data  (tx_data),
        .tx       (tx),
        .tx_busy  (tx_busy),
        .tx_done  (tx_done)
    );

    // 100 MHz clock.
    always #(CLK_PERIOD / 2) clk = ~clk;


    // ------------------------------------------------
    // Confirm that the transmitter remains idle.
    // ------------------------------------------------
    task check_idle;
        input integer number_of_cycles;

        integer k;
        reg bad_activity;

        begin
            bad_activity = 0;

            for (k = 0; k < number_of_cycles; k = k + 1) begin
                @(negedge clk);

                if (tx !== 1'b1 ||
                    tx_busy !== 1'b0 ||
                    tx_done !== 1'b0)
                    bad_activity = 1;
            end

            if (bad_activity) begin
                $display("FAIL: unexpected activity while idle");
                errors = errors + 1;
            end
        end
    endtask


    // ------------------------------------------------
    // Transmit and independently decode one byte.
    //
    // inject_busy = 1 also requests another byte
    // during transmission. That request must be ignored.
    // ------------------------------------------------
    task check_byte;
        input [7:0] value;
        input       inject_busy;

        integer i;
        integer errors_before;
        reg [7:0] received;
        time start_time;

        begin
            wait (tx_busy == 1'b0);

            errors_before = errors;
            received = 0;

            @(negedge clk);
            tx_data  = value;
            tx_start = 1'b1;

            fork
                // Keep the initial request one clock long.
                begin
                    @(negedge clk);
                    tx_start = 1'b0;
                end

                // Independent serial-output checker.
                begin
                    @(negedge tx);
                    start_time = $time;

                    // Middle of the start bit.
                    #(BIT_TIME / 2);

                    if (tx !== 1'b0 ||
                        tx_busy !== 1'b1) begin
                        $display("FAIL: start bit or busy signal");
                        errors = errors + 1;
                    end

                    // Data bits arrive least significant first.
                    for (i = 0; i < 8; i = i + 1) begin
                        #(BIT_TIME);
                        received[i] = tx;

                        if (tx_busy !== 1'b1 ||
                            tx_done !== 1'b0) begin
                            $display(
                                "FAIL: busy/done during data bit %0d",
                                i
                            );
                            errors = errors + 1;
                        end
                    end

                    // Middle of the stop bit.
                    #(BIT_TIME);

                    if (tx !== 1'b1 ||
                        tx_busy !== 1'b1 ||
                        tx_done !== 1'b0) begin
                        $display("FAIL: stop-bit outputs");
                        errors = errors + 1;
                    end

                    if (received !== value) begin
                        $display(
                            "FAIL: expected %02h, received %02h",
                            value, received
                        );
                        errors = errors + 1;
                    end

                    // Completion must follow ten bit periods.
                    @(posedge tx_done);
                    #1;

                    if (($time - start_time) !=
                        (10 * BIT_TIME + 1)) begin
                        $display("FAIL: incorrect frame duration");
                        errors = errors + 1;
                    end

                    if (tx_busy !== 1'b0 ||
                        tx !== 1'b1) begin
                        $display("FAIL: completion outputs");
                        errors = errors + 1;
                    end

                    // Completion pulse must last one clock.
                    @(posedge clk);
                    #1;

                    if (tx_done !== 1'b0) begin
                        $display("FAIL: tx_done pulse too long");
                        errors = errors + 1;
                    end
                end

                // Optional request while the transmitter is busy.
                begin
                    if (inject_busy) begin
                        #(3 * BIT_TIME);

                        @(negedge clk);
                        tx_data  = 8'hF0;
                        tx_start = 1'b1;

                        @(negedge clk);
                        tx_start = 1'b0;
                    end
                end
            join

            if (inject_busy) begin
                // No queued transmission should follow.
                check_idle(11 * CLKS_PER_BIT);
            end

            tests = tests + 1;

            if (errors == errors_before) begin
                if (inject_busy)
                    $display(
                        "PASS: byte %02h correct; busy request ignored",
                        value
                    );
                else
                    $display(
                        "PASS: sent %02h, received %02h",
                        value, received
                    );
            end
        end
    endtask


    // ------------------------------------------------
    // Run the complete transmitter test sequence.
    // ------------------------------------------------
    initial begin
        $display("====================================");
        $display(" UART TRANSMITTER TESTS");
        $display("====================================");

        // Initial reset.
        repeat (5) @(negedge clk);
        rst = 1'b0;

        check_idle(5);

        // Six normal byte tests.
        check_byte(8'h41, 1'b0);
        check_byte(8'h00, 1'b0);
        check_byte(8'hFF, 1'b0);
        check_byte(8'h55, 1'b0);
        check_byte(8'hAA, 1'b0);
        check_byte(8'h81, 1'b0);

        // Seventh test: request another byte while busy.
        check_byte(8'hA5, 1'b1);

        // Eighth test: reset during transmission.
        errors_before_reset = errors;

        @(negedge clk);
        tx_data  = 8'h55;
        tx_start = 1'b1;

        @(negedge clk);
        tx_start = 1'b0;

        #(3 * BIT_TIME);

        @(negedge clk);

        if (tx_busy !== 1'b1) begin
            $display("FAIL: transmitter was not busy before reset");
            errors = errors + 1;
        end

        rst = 1'b1;

        // Check outputs after reset has been clocked.
        @(negedge clk);

        if (tx !== 1'b1 ||
            tx_busy !== 1'b0 ||
            tx_done !== 1'b0) begin
            $display("FAIL: reset did not restore idle");
            errors = errors + 1;
        end

        @(negedge clk);
        rst = 1'b0;

        // The aborted frame must not resume or finish.
        check_idle(11 * CLKS_PER_BIT);

        tests = tests + 1;

        if (errors == errors_before_reset)
            $display(
                "PASS: reset aborted transmission; no false completion"
            );

        // Ninth test: fresh transmission after reset.
        check_byte(8'h3C, 1'b0);

        check_idle(5);

        $display("");
        $display("====================================");
        $display(" UART TRANSMITTER TEST RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests);
        $display("Errors: %0d", errors);

        if (errors == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end


    // Watchdog prevents the simulation hanging forever.
    initial begin
        #2_000_000;
        $display("FAIL: simulation timeout");
        $finish;
    end

endmodule