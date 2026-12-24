`timescale 1ns / 1ps

module transfer_controller (
    input wire clk,
    input wire rst,

    // Valid START packet from start_packet_parser.
    input wire        start_valid,
    input wire [15:0] message_length,

    // Valid DATA packet from data_packet_parser.
    input wire         data_packet_valid,
    input wire [7:0]   sequence_number,
    input wire [7:0]   data_length,
    input wire [127:0] payload,

    // Error notifications from the parsers and router.
    input wire start_packet_error,
    input wire data_packet_error,
    input wire router_error,

    // Accepted payload notification.
    // These fields are meaningful when accepted_valid is high.
    output reg         accepted_valid,
    output reg [7:0]   accepted_sequence,
    output reg [7:0]   accepted_length,
    output reg [127:0] accepted_payload,

    // Internal response request.
    // response_ack = 1: ACK
    // response_ack = 0: NACK
    //
    // response_sequence = FF for a START response.
    // For DATA, it identifies the packet being acknowledged
    // or the sequence currently expected after an error.
    output reg       response_valid,
    output reg       response_ack,
    output reg [7:0] response_sequence,

    // Transfer status.
    output reg        transfer_active,
    output reg        transfer_complete,
    output reg [15:0] total_length,
    output reg [15:0] bytes_received,
    output reg [7:0]  expected_sequence
);

    // Remember the most recently accepted DATA packet.
    // This helps detect a retry if its ACK was lost.
    reg         have_last_packet;
    reg [7:0]   last_sequence;
    reg [7:0]   last_length;
    reg [127:0] last_payload;

    // One extra bit prevents overflow in the addition.
    wire [16:0] new_byte_count;

    assign new_byte_count =
        {1'b0, bytes_received} + {9'd0, data_length};

    always @(posedge clk) begin
        if (rst) begin
            accepted_valid    <= 1'b0;
            accepted_sequence <= 8'd0;
            accepted_length   <= 8'd0;
            accepted_payload  <= 128'd0;

            response_valid    <= 1'b0;
            response_ack      <= 1'b0;
            response_sequence <= 8'd0;

            transfer_active   <= 1'b0;
            transfer_complete <= 1'b0;
            total_length      <= 16'd0;
            bytes_received    <= 16'd0;
            expected_sequence <= 8'd0;

            have_last_packet  <= 1'b0;
            last_sequence     <= 8'd0;
            last_length       <= 8'd0;
            last_payload      <= 128'd0;
        end
        else begin
            // One-clock notification pulses.
            accepted_valid    <= 1'b0;
            response_valid    <= 1'b0;
            transfer_complete <= 1'b0;

            // Priority 1: an invalid or incomplete packet.
            if (start_packet_error ||
                data_packet_error ||
                router_error) begin

                response_valid <= 1'b1;
                response_ack   <= 1'b0;

                if (start_packet_error)
                    response_sequence <= 8'hFF;
                else
                    response_sequence <= expected_sequence;
            end

            // Priority 2: valid START packet.
            else if (start_valid) begin
                response_valid    <= 1'b1;
                response_sequence <= 8'hFF;

                if ((message_length < 16'd1) ||
                    (message_length > 16'd256)) begin

                    // Defensive check: the START parser already
                    // checks this, but the controller checks too.
                    response_ack <= 1'b0;
                end

                else if (!transfer_active) begin
                    // Begin a new transfer.
                    transfer_active   <= 1'b1;
                    total_length      <= message_length;
                    bytes_received    <= 16'd0;
                    expected_sequence <= 8'd0;

                    have_last_packet  <= 1'b0;

                    response_ack      <= 1'b1;
                end

                else if ((bytes_received == 16'd0) &&
                         (message_length == total_length)) begin

                    // Same START received again before any DATA:
                    // likely a retry after a lost START ACK.
                    response_ack <= 1'b1;
                end

                else begin
                    // Do not restart an active transfer.
                    response_ack <= 1'b0;
                end
            end

            // Priority 3: valid DATA packet.
            else if (data_packet_valid) begin
                response_valid    <= 1'b1;
                response_sequence <= sequence_number;

                // A retry of the last accepted packet. Compare
                // sequence, length and all payload bytes so that
                // different data with the same sequence isn't
                // mistaken for a duplicate.
                //
                // This check also works after transfer completion,
                // allowing the final packet's ACK to be repeated.
                if (have_last_packet &&
                    (sequence_number == last_sequence) &&
                    (data_length == last_length) &&
                    (payload == last_payload)) begin

                    response_ack <= 1'b1;
                end

                else if (!transfer_active) begin
                    // No START has opened a transfer.
                    response_ack <= 1'b0;
                end

                else if (sequence_number != expected_sequence) begin
                    // Packet is out of order.
                    response_ack <= 1'b0;
                end

                else if ((data_length < 8'd1) ||
                         (data_length > 8'd16)) begin
                    // Defensive check: parser also checks this.
                    response_ack <= 1'b0;
                end

                else if (new_byte_count > {1'b0, total_length}) begin
                    // Packet would exceed the announced length.
                    response_ack <= 1'b0;
                end

                else begin
                    // Accept a new packet exactly once.
                    accepted_valid    <= 1'b1;
                    accepted_sequence <= sequence_number;
                    accepted_length   <= data_length;
                    accepted_payload  <= payload;

                    bytes_received    <= new_byte_count[15:0];
                    expected_sequence <= expected_sequence + 1'b1;

                    have_last_packet  <= 1'b1;
                    last_sequence     <= sequence_number;
                    last_length       <= data_length;
                    last_payload      <= payload;

                    response_ack      <= 1'b1;

                    if (new_byte_count == {1'b0, total_length}) begin
                        transfer_active   <= 1'b0;
                        transfer_complete <= 1'b1;
                    end
                end
            end
        end
    end

endmodule