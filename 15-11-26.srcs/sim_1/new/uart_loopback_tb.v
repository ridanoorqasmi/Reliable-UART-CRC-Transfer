`timescale 1ns / 1ps

module uart_loopback_tb;

    localparam integer CLK_FREQ   = 100_000_000;
    localparam integer BAUD_RATE  = 115200;
    localparam integer CLK_PERIOD = 10;

    localparam integer CLKS_PER_BIT =
        CLK_FREQ / BAUD_RATE;

    reg       clk      = 0;
    reg       rst      = 1;
    reg       tx_start = 0;
    reg [7:0] tx_data  = 0;

    // This wire connects the two actual modules.
    wire serial_link;

    wire tx_busy;
    wire tx_done;

    wire [7:0] rx_data;
    wire       rx_done;
    wire       rx_busy;
    wire       rx_error;

    integer errors       = 0;
    integer sent_count   = 0;
    integer recv_count   = 0;
    integer tx_finished  = 0;
    integer frame_errors = 0;
    integer groups       = 0;
    integer i;

    integer group_errors;
    integer group_sent;
    integer group_recv;
    integer group_finished;

    reg previous_tx_done = 0;
    reg previous_rx_done = 0;

    reg [7:0] expected [0:511];


    uart_tx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE)
    ) transmitter (
        .clk      (clk),
        .rst      (rst),
        .tx_start (tx_start),
        .tx_data  (tx_data),
        .tx       (serial_link),
        .tx_busy  (tx_busy),
        .tx_done  (tx_done)
    );


    uart_rx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD_RATE(BAUD_RATE)
    ) receiver (
        .clk      (clk),
        .rst      (rst),
        .rx       (serial_link),
        .rx_data  (rx_data),
        .rx_done  (rx_done),
        .rx_busy  (rx_busy),
        .rx_error (rx_error)
    );


    always #(CLK_PERIOD / 2) clk = ~clk;


    // -----------------------------------------------
    // Check every received byte against the send queue.
    // -----------------------------------------------
    always @(posedge clk) begin
        #1;

        if (rst) begin
            previous_tx_done = 0;
            previous_rx_done = 0;
        end
        else begin
            if (tx_done && previous_tx_done) begin
                $display("FAIL: tx_done pulse too long");
                errors = errors + 1;
            end

            if (rx_done && previous_rx_done) begin
                $display("FAIL: rx_done pulse too long");
                errors = errors + 1;
            end

            if (tx_done)
                tx_finished = tx_finished + 1;

            if (rx_error) begin
                $display("FAIL: unexpected framing error");
                frame_errors = frame_errors + 1;
                errors = errors + 1;
            end

            if (rx_done) begin
                if (recv_count >= sent_count) begin
                    $display(
                        "FAIL: extra received byte %02h",
                        rx_data
                    );
                    errors = errors + 1;
                end
                else if (rx_data !== expected[recv_count]) begin
                    $display(
                        "FAIL: byte %0d expected %02h, got %02h",
                        recv_count,
                        expected[recv_count],
                        rx_data
                    );
                    errors = errors + 1;
                end

                recv_count = recv_count + 1;
            end

            previous_tx_done = tx_done;
            previous_rx_done = rx_done;
        end
    end


    // -----------------------------------------------
    // Send one byte through the actual transmitter.
    // Do not wait for rx_done: it may occur before
    // the transmitter completes its full stop bit.
    // -----------------------------------------------
    task send_byte;
        input [7:0] value;

        begin
            wait (tx_busy == 1'b0);

            @(negedge clk);

            expected[sent_count] = value;
            sent_count = sent_count + 1;

            tx_data  = value;
            tx_start = 1'b1;

            @(negedge clk);
            tx_start = 1'b0;

            wait (tx_busy == 1'b0);
        end
    endtask


    task begin_group;
        input [8*80-1:0] description;

        begin
            $display("");
            $display("TEST GROUP: %0s", description);

            group_errors   = errors;
            group_sent     = sent_count;
            group_recv     = recv_count;
            group_finished = tx_finished;
        end
    endtask


    task end_group;
        input integer wanted;

        begin
            // Allow output monitors to finish updating.
            @(negedge clk);

            if ((sent_count - group_sent) != wanted ||
                (recv_count - group_recv) != wanted ||
                (tx_finished - group_finished) != wanted) begin

                $display(
                    "FAIL: expected %0d; sent=%0d received=%0d completed=%0d",
                    wanted,
                    sent_count - group_sent,
                    recv_count - group_recv,
                    tx_finished - group_finished
                );

                errors = errors + 1;
            end

            groups = groups + 1;

            if (errors == group_errors)
                $display(
                    "PASS: all %0d bytes matched in order",
                    wanted
                );
        end
    endtask


    initial begin
        $display("====================================");
        $display(" UART TRANSMITTER-RECEIVER LOOPBACK");
        $display("====================================");

        repeat (5) @(negedge clk);
        rst = 1'b0;

        repeat (5) @(negedge clk);

        // Group 1: familiar patterns.
        begin_group("Six standard patterns");

        send_byte(8'h41);
        send_byte(8'h00);
        send_byte(8'hFF);
        send_byte(8'h55);
        send_byte(8'hAA);
        send_byte(8'h81);

        end_group(6);

        // Group 2: every possible eight-bit value.
        begin_group("All 256 possible byte values");

        for (i = 0; i < 256; i = i + 1)
            send_byte(i[7:0]);

        end_group(256);

        // Group 3: sixteen sequential bytes.
        // This is a byte-stream test, not packet parsing.
        begin_group("Sixteen-byte continuous sequence");

        for (i = 0; i < 16; i = i + 1)
            send_byte(8'hA0 + i);

        end_group(16);

        // Observe idle long enough to catch extra frames.
        repeat (12 * CLKS_PER_BIT) @(negedge clk);

        if (sent_count != recv_count ||
            sent_count != tx_finished) begin
            $display("FAIL: final byte counts do not match");
            errors = errors + 1;
        end

        if (serial_link !== 1'b1 ||
            tx_busy !== 1'b0 ||
            rx_busy !== 1'b0) begin
            $display("FAIL: modules did not return to idle");
            errors = errors + 1;
        end

        $display("");
        $display("====================================");
        $display(" UART LOOPBACK TEST RESULTS");
        $display("====================================");
        $display("Test groups: %0d", groups);
        $display("Bytes sent: %0d", sent_count);
        $display("TX completions: %0d", tx_finished);
        $display("Bytes received: %0d", recv_count);
        $display("Framing errors: %0d", frame_errors);
        $display("Test failures: %0d", errors);

        if (errors == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end


    // 30 ms watchdog.
    initial begin
        #30_000_000;
        $display("FAIL: loopback simulation timeout");
        $finish;
    end

endmodule