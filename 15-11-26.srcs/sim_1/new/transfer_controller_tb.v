`timescale 1ns / 1ps

module transfer_controller_tb;

    reg clk;
    reg rst;

    reg        start_valid;
    reg [15:0] message_length;

    reg         data_packet_valid;
    reg [7:0]   sequence_number;
    reg [7:0]   data_length;
    reg [127:0] payload;

    reg start_packet_error;
    reg data_packet_error;
    reg router_error;

    wire         accepted_valid;
    wire [7:0]   accepted_sequence;
    wire [7:0]   accepted_length;
    wire [127:0] accepted_payload;

    wire       response_valid;
    wire       response_ack;
    wire [7:0] response_sequence;

    wire        transfer_active;
    wire        transfer_complete;
    wire [15:0] total_length;
    wire [15:0] bytes_received;
    wire [7:0]  expected_sequence;

    integer tests;
    integer failures;

    localparam [127:0] HELLO =
        128'h48454C4C4F0000000000000000000000;

    localparam [127:0] ABC =
        128'h41424300000000000000000000000000;

    localparam [127:0] DE =
        128'h44450000000000000000000000000000;

    localparam [127:0] CHANGED =
        128'h58424300000000000000000000000000;

    transfer_controller dut (
        .clk                 (clk),
        .rst                 (rst),

        .start_valid         (start_valid),
        .message_length      (message_length),

        .data_packet_valid   (data_packet_valid),
        .sequence_number     (sequence_number),
        .data_length         (data_length),
        .payload             (payload),

        .start_packet_error  (start_packet_error),
        .data_packet_error   (data_packet_error),
        .router_error        (router_error),

        .accepted_valid      (accepted_valid),
        .accepted_sequence   (accepted_sequence),
        .accepted_length     (accepted_length),
        .accepted_payload    (accepted_payload),

        .response_valid      (response_valid),
        .response_ack        (response_ack),
        .response_sequence   (response_sequence),

        .transfer_active     (transfer_active),
        .transfer_complete   (transfer_complete),
        .total_length        (total_length),
        .bytes_received      (bytes_received),
        .expected_sequence   (expected_sequence)
    );

    // 100 MHz clock.
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Check outputs immediately after the controller
    // processes an input pulse.
    task check_result;
        input expected_ack;
        input [7:0] expected_response_seq;
        input expected_accept;
        input expected_complete;
        input expected_active;
        input [15:0] expected_bytes;
        input [7:0] expected_next_seq;

        begin
            @(posedge clk);
            #1;

            tests = tests + 1;

            if ((response_valid === 1'b1) &&
                (response_ack === expected_ack) &&
                (response_sequence === expected_response_seq) &&
                (accepted_valid === expected_accept) &&
                (transfer_complete === expected_complete) &&
                (transfer_active === expected_active) &&
                (bytes_received === expected_bytes) &&
                (expected_sequence === expected_next_seq)) begin

                $display("PASS");
            end
            else begin
                failures = failures + 1;

                $display("FAIL");
                $display(" response_valid: got %b, expected 1",
                         response_valid);
                $display(" response_ack: got %b, expected %b",
                         response_ack, expected_ack);
                $display(" response_sequence: got %h, expected %h",
                         response_sequence, expected_response_seq);
                $display(" accepted_valid: got %b, expected %b",
                         accepted_valid, expected_accept);
                $display(" transfer_complete: got %b, expected %b",
                         transfer_complete, expected_complete);
                $display(" transfer_active: got %b, expected %b",
                         transfer_active, expected_active);
                $display(" bytes_received: got %0d, expected %0d",
                         bytes_received, expected_bytes);
                $display(" expected_sequence: got %0d, expected %0d",
                         expected_sequence, expected_next_seq);
            end
        end
    endtask

    // Put a START event on the inputs.
    task apply_start;
        input [15:0] length_value;
        begin
            @(negedge clk);
            message_length = length_value;
            start_valid = 1'b1;
        end
    endtask

    // Put a DATA event on the inputs.
    task apply_data;
        input [7:0] seq_value;
        input [7:0] length_value;
        input [127:0] payload_value;
        begin
            @(negedge clk);
            sequence_number = seq_value;
            data_length = length_value;
            payload = payload_value;
            data_packet_valid = 1'b1;
        end
    endtask

    // Remove inputs after an event has been checked.
    task clear_inputs;
        begin
            @(negedge clk);
            start_valid = 1'b0;
            data_packet_valid = 1'b0;
            start_packet_error = 1'b0;
            data_packet_error = 1'b0;
            router_error = 1'b0;
        end
    endtask

    initial begin
        rst = 1'b1;

        start_valid = 1'b0;
        message_length = 16'd0;

        data_packet_valid = 1'b0;
        sequence_number = 8'd0;
        data_length = 8'd0;
        payload = 128'd0;

        start_packet_error = 1'b0;
        data_packet_error = 1'b0;
        router_error = 1'b0;

        tests = 0;
        failures = 0;

        repeat (3) @(negedge clk);
        rst = 1'b0;

        $display("====================================");
        $display(" TRANSFER CONTROLLER TESTS");
        $display("====================================");

        // 1: DATA without START must be rejected.
        $display("\nTEST 1: DATA before START");
        apply_data(8'd0, 8'd5, HELLO);
        check_result(0, 8'd0, 0, 0, 0, 16'd0, 8'd0);
        clear_inputs;

        // 2: START a five-byte transfer.
        $display("\nTEST 2: Valid START");
        apply_start(16'd5);
        check_result(1, 8'hFF, 0, 0, 1, 16'd0, 8'd0);
        clear_inputs;

        // 3: Repeated START before DATA should be ACKed.
        $display("\nTEST 3: Repeated START");
        apply_start(16'd5);
        check_result(1, 8'hFF, 0, 0, 1, 16'd0, 8'd0);
        clear_inputs;

        // 4: First packet contains three bytes.
        $display("\nTEST 4: Accept first DATA packet");
        apply_data(8'd0, 8'd3, ABC);
        check_result(1, 8'd0, 1, 0, 1, 16'd3, 8'd1);

        if ((accepted_sequence !== 8'd0) ||
            (accepted_length !== 8'd3) ||
            (accepted_payload !== ABC)) begin
            failures = failures + 1;
            $display("FAIL: Accepted output contents incorrect");
        end

        clear_inputs;

        // 5: Retry must be ACKed, but not accepted twice.
        $display("\nTEST 5: Retry first DATA packet");
        apply_data(8'd0, 8'd3, ABC);
        check_result(1, 8'd0, 0, 0, 1, 16'd3, 8'd1);
        clear_inputs;

        // 6: Same sequence with different payload is rejected.
        $display("\nTEST 6: Same sequence, different payload");
        apply_data(8'd0, 8'd3, CHANGED);
        check_result(0, 8'd0, 0, 0, 1, 16'd3, 8'd1);
        clear_inputs;

        // 7: Out-of-order sequence is rejected.
        $display("\nTEST 7: Out-of-order packet");
        apply_data(8'd2, 8'd2, DE);
        check_result(0, 8'd2, 0, 0, 1, 16'd3, 8'd1);
        clear_inputs;

        // 8: Packet would exceed the total length of five.
        $display("\nTEST 8: DATA exceeds message length");
        apply_data(8'd1, 8'd3, ABC);
        check_result(0, 8'd1, 0, 0, 1, 16'd3, 8'd1);
        clear_inputs;

        // 9: Parser error produces a NACK.
        $display("\nTEST 9: DATA parser error");
        @(negedge clk);
        data_packet_error = 1'b1;
        check_result(0, 8'd1, 0, 0, 1, 16'd3, 8'd1);
        clear_inputs;

        // 10: Remaining two bytes complete the transfer.
        $display("\nTEST 10: Accept final DATA packet");
        apply_data(8'd1, 8'd2, DE);
        check_result(1, 8'd1, 1, 1, 0, 16'd5, 8'd2);
        clear_inputs;

        // 11: Retry final packet after a lost ACK.
        $display("\nTEST 11: Retry final DATA packet");
        apply_data(8'd1, 8'd2, DE);
        check_result(1, 8'd1, 0, 0, 0, 16'd5, 8'd2);
        clear_inputs;

        // 12: Begin a new transfer after completion.
        $display("\nTEST 12: Start a new transfer");
        apply_start(16'd5);
        check_result(1, 8'hFF, 0, 0, 1, 16'd0, 8'd0);
        clear_inputs;

        // 13: Reject a START that would interrupt a transfer.
        $display("\nTEST 13: Different START during active transfer");
        apply_start(16'd6);
        check_result(0, 8'hFF, 0, 0, 1, 16'd0, 8'd0);
        clear_inputs;

        $display("\n====================================");
        $display(" TRANSFER CONTROLLER RESULTS");
        $display("====================================");
        $display("Tests completed: %0d", tests);
        $display("Failures: %0d", failures);

        if (failures == 0)
            $display("OVERALL RESULT: PASS");
        else
            $display("OVERALL RESULT: FAIL");

        $finish;
    end

    initial begin
        #100000;
        $display("ERROR: Testbench watchdog timeout");
        $finish;
    end

endmodule