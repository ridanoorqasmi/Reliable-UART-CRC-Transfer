`timescale 1ns / 1ps

module crc16_tb;

    reg        clk        = 0;
    reg        rst        = 0;
    reg        crc_clear  = 0;
    reg        data_valid = 0;
    reg [7:0]  data_in    = 0;

    wire [15:0] crc_out;

    integer tests  = 0;
    integer errors = 0;
    integer i;

    localparam [15:0] ORIGINAL_PACKET_CRC = 16'h1B0B;

    crc16 dut (
        .clk        (clk),
        .rst        (rst),
        .crc_clear  (crc_clear),
        .data_valid (data_valid),
        .data_in    (data_in),
        .crc_out    (crc_out)
    );

    // 100 MHz simulation clock.
    always #5 clk = ~clk;


    // -----------------------------------------------
    // Start a fresh CRC calculation.
    // -----------------------------------------------
    task clear_crc;
        begin
            @(negedge clk);
            crc_clear  = 1'b1;
            data_valid = 1'b0;

            @(negedge clk);
            crc_clear = 1'b0;
        end
    endtask


    // -----------------------------------------------
    // Process one byte.
    // -----------------------------------------------
    task send_byte;
        input [7:0] value;

        begin
            @(negedge clk);
            data_in    = value;
            data_valid = 1'b1;

            @(negedge clk);
            data_valid = 1'b0;
        end
    endtask


    // -----------------------------------------------
    // Compare actual CRC with an expected value.
    // -----------------------------------------------
    task check_crc;
        input [8*70-1:0] description;
        input [15:0] expected;

        begin
            tests = tests + 1;

            if (crc_out === expected) begin
                $display(
                    "PASS: %0s | CRC = %04h",
                    description,
                    crc_out
                );
            end
            else begin
                $display(
                    "FAIL: %0s | expected %04h, got %04h",
                    description,
                    expected,
                    crc_out
                );

                errors = errors + 1;
            end
        end
    endtask


    // -----------------------------------------------
    // Send the ASCII text "123456789".
    // -----------------------------------------------
    task send_standard_text;
        begin
            send_byte(8'h31); // 1
            send_byte(8'h32); // 2
            send_byte(8'h33); // 3
            send_byte(8'h34); // 4
            send_byte(8'h35); // 5
            send_byte(8'h36); // 6
            send_byte(8'h37); // 7
            send_byte(8'h38); // 8
            send_byte(8'h39); // 9
        end
    endtask


    // -----------------------------------------------
    // Example protected packet fields:
    //
    // Type:     01
    // Sequence: sequence_number
    // Length:   05
    // Data:     HELLO followed by 11 zero bytes
    //
    // first_letter can be changed to inject an error.
    // -----------------------------------------------
    task send_example_packet;
        input [7:0] sequence_number;
        input [7:0] first_letter;

        integer j;

        begin
            send_byte(8'h01);            // Example type
            send_byte(sequence_number);  // Sequence
            send_byte(8'h05);            // Useful length

            send_byte(first_letter);     // H or changed byte
            send_byte(8'h45);            // E
            send_byte(8'h4C);            // L
            send_byte(8'h4C);            // L
            send_byte(8'h4F);            // O

            for (j = 0; j < 11; j = j + 1)
                send_byte(8'h00);        // Padding
        end
    endtask


    initial begin
        $display("====================================");
        $display(" CRC-16 HARDWARE TESTS");
        $display("====================================");

        // -------------------------------------------
        // Test 1: Reset / empty input.
        // -------------------------------------------
        @(negedge clk);
        rst = 1'b1;

        @(negedge clk);
        rst = 1'b0;

        check_crc(
            "Reset and empty input",
            16'hFFFF
        );


        // -------------------------------------------
        // Test 2: Standard known reference value.
        // -------------------------------------------
        clear_crc;
        send_standard_text;

        check_crc(
            "ASCII 123456789",
            16'h29B1
        );


        // -------------------------------------------
        // Test 3: Sixteen zero bytes.
        // -------------------------------------------
        clear_crc;

        for (i = 0; i < 16; i = i + 1)
            send_byte(8'h00);

        check_crc(
            "16 zero bytes",
            16'h6A0A
        );


        // -------------------------------------------
        // Test 4: Sixteen FF bytes.
        // -------------------------------------------
        clear_crc;

        for (i = 0; i < 16; i = i + 1)
            send_byte(8'hFF);

        check_crc(
            "16 FF bytes",
            16'h6A4B
        );


        // -------------------------------------------
        // Test 5: Example packet containing HELLO.
        // -------------------------------------------
        clear_crc;
        send_example_packet(8'h00, 8'h48);

        check_crc(
            "Original packet: HELLO",
            ORIGINAL_PACKET_CRC
        );


        // -------------------------------------------
        // Test 6: Flip one bit in H (48 -> 49).
        // HELLO becomes IELLO.
        // -------------------------------------------
        clear_crc;
        send_example_packet(8'h00, 8'h49);

        check_crc(
            "Changed data: HELLO to IELLO",
            16'hB32F
        );


        // -------------------------------------------
        // Test 7: Flip a bit in sequence number.
        // -------------------------------------------
        clear_crc;
        send_example_packet(8'h01, 8'h48);

        check_crc(
            "Changed sequence number",
            16'hEB3A
        );


        // -------------------------------------------
        // Test 8: data_in changes while data_valid = 0.
        // CRC must remain unchanged.
        // -------------------------------------------
        @(negedge clk);
        data_in    = 8'hA5;
        data_valid = 1'b0;

        repeat (3) @(negedge clk);

        check_crc(
            "Hold CRC when data_valid is low",
            16'hEB3A
        );


        // -------------------------------------------
        // Test 9: crc_clear has priority over data.
        // -------------------------------------------
        @(negedge clk);
        crc_clear  = 1'b1;
        data_valid = 1'b1;
        data_in    = 8'hAA;

        @(negedge clk);
        crc_clear  = 1'b0;
        data_valid = 1'b0;

        check_crc(
            "Clear takes priority over data",
            16'hFFFF
        );


        // -------------------------------------------
        // Test 10: reset has priority over data.
        // -------------------------------------------
        @(negedge clk);
        rst        = 1'b1;
        data_valid = 1'b1;
        data_in    = 8'h55;

        @(negedge clk);
        rst        = 1'b0;
        data_valid = 1'b0;

        check_crc(
            "Reset takes priority over data",
            16'hFFFF
        );


        // -------------------------------------------
        // Test 11: Start another calculation.
        // The previous data must not carry over.
        // -------------------------------------------
        clear_crc;
        send_standard_text;

        check_crc(
            "Fresh calculation after previous tests",
            16'h29B1
        );


        $display("");
        $display("====================================");
        $display(" CRC-16 TEST RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests);
        $display("Errors: %0d", errors);

        if (errors == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end


    // Prevent an accidental endless simulation.
    initial begin
        #100_000;
        $display("FAIL: simulation timeout");
        $finish;
    end

endmodule