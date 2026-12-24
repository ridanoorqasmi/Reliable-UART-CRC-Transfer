`timescale 1ns / 1ps

module reliable_receiver #(
    parameter integer CLK_FREQ       = 100_000_000,
    parameter integer BAUD_RATE      = 115200,
    parameter integer TIMEOUT_CYCLES = 10_000_000
)(
    input wire clk,
    input wire rst,

    // Serial connection to laptop.
    input  wire uart_rx_pin,
    output wire uart_tx_pin,

    // External memory read access.
    input  wire [7:0] read_address,
    output wire [7:0] read_data,

    // Transfer status.
    output wire        transfer_active,
    output reg         message_complete,
    output wire [15:0] message_length,
    output wire [15:0] bytes_received,

    // Response queue overflow indicator.
    output wire response_overflow
);

    // -------------------------------------------------------
    // UART receiver outputs
    // -------------------------------------------------------

    wire [7:0] rx_data;
    wire       rx_done;
    wire       rx_busy;
    wire       rx_error;

    uart_rx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) uart_receiver (
        .clk      (clk),
        .rst      (rst),
        .rx       (uart_rx_pin),

        .rx_data  (rx_data),
        .rx_done  (rx_done),
        .rx_busy  (rx_busy),
        .rx_error (rx_error)
    );

    // -------------------------------------------------------
    // Router and parser connections
    // -------------------------------------------------------

    wire [7:0] start_byte;
    wire       start_byte_valid;
    wire       start_uart_error;

    wire [7:0] data_byte;
    wire       data_byte_valid;
    wire       data_uart_error;

    wire        start_valid;
    wire [15:0] start_length;
    wire        start_packet_error;

    wire         data_packet_valid;
    wire [7:0]   sequence_number;
    wire [7:0]   data_length;
    wire [127:0] payload;
    wire         data_packet_error;

    wire router_error;
    wire router_readback_request;

    packet_router #(
        .TIMEOUT_CYCLES (TIMEOUT_CYCLES)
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

        .router_error       (router_error),
        .readback_request   (router_readback_request)
    );

    // -------------------------------------------------------
    // START packet parser
    // -------------------------------------------------------

    start_packet_parser #(
        .TIMEOUT_CYCLES (TIMEOUT_CYCLES)
    ) start_parser (
        .clk            (clk),
        .rst            (rst),

        .byte_in        (start_byte),
        .byte_valid     (start_byte_valid),
        .uart_error     (start_uart_error),

        .start_valid    (start_valid),
        .message_length (start_length),
        .packet_error   (start_packet_error)
    );

    // -------------------------------------------------------
    // DATA packet parser
    // -------------------------------------------------------

    data_packet_parser #(
        .TIMEOUT_CYCLES (TIMEOUT_CYCLES)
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

    // -------------------------------------------------------
    // Transfer controller
    // -------------------------------------------------------

    wire         accepted_valid;
    wire [7:0]   accepted_sequence;
    wire [7:0]   accepted_length;
    wire [127:0] accepted_payload;

    wire       response_valid;
    wire       response_ack;
    wire [7:0] response_sequence;

    wire       controller_complete;
    wire [7:0] expected_sequence;

    transfer_controller controller (
        .clk                 (clk),
        .rst                 (rst),

        .start_valid         (start_valid),
        .message_length      (start_length),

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
        .transfer_complete   (controller_complete),
        .total_length        (message_length),
        .bytes_received      (bytes_received),
        .expected_sequence   (expected_sequence)
    );

    // -------------------------------------------------------
    // Message storage
    // -------------------------------------------------------

    reg [7:0] message_memory [0:255];

    wire [15:0] write_base;

    wire [7:0] readback_address;
    wire [7:0] readback_data;

    reg message_available;

    // Information about the packet currently being written.
    reg         write_busy;
    reg [7:0]   write_address;
    reg [7:0]   write_length;
    reg [4:0]   write_index;
    reg [127:0] write_payload;
    reg         write_is_final;

    // The controller has updated bytes_received by the time
    // this module observes accepted_valid.
    assign write_base = bytes_received - accepted_length;

    // External read port.
    assign read_data = message_memory[read_address];

    // Separate read port used by readback_sender.
    assign readback_data = message_memory[readback_address];

    always @(posedge clk) begin
        if (rst) begin
            write_busy       <= 1'b0;
            write_address    <= 8'd0;
            write_length     <= 8'd0;
            write_index      <= 5'd0;
            write_payload    <= 128'd0;
            write_is_final   <= 1'b0;
            message_complete <= 1'b0;
        end
        else begin
            // Default: completion is a one-clock pulse.
            message_complete <= 1'b0;

            // Capture an accepted packet for writing.
            if (accepted_valid && !write_busy) begin
                write_busy     <= 1'b1;
                write_address  <= write_base[7:0];
                write_length   <= accepted_length;
                write_index    <= 5'd0;
                write_payload  <= accepted_payload;
                write_is_final <= controller_complete;
            end

            // Write one byte per clock cycle.
            else if (write_busy) begin
                message_memory[write_address] <=
                    write_payload[127:120];

                // Shift the next byte into position.
                write_payload <= {
                    write_payload[119:0],
                    8'd0
                };

                // Check if this was the final byte
                // of the accepted packet.
                if ((write_index + 5'd1) == write_length) begin
                    write_busy <= 1'b0;

                    // Signal completion only after the final
                    // byte of the message has been written.
                    if (write_is_final)
                        message_complete <= 1'b1;
                end
                else begin
                    write_index   <= write_index + 1'b1;
                    write_address <= write_address + 1'b1;
                end
            end
        end
    end

    // -------------------------------------------------------
    // Remember whether a completed message is available
    // -------------------------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            message_available <= 1'b0;
        end
        else begin
            // A new START after completion begins a new message.
            if (start_valid && !transfer_active)
                message_available <= 1'b0;

            if (message_complete)
                message_available <= 1'b1;
        end
    end

    // -------------------------------------------------------
    // ACK/NACK and readback transmission
    // -------------------------------------------------------

    wire response_tx_busy;

    wire readback_busy;
    wire readback_done;
    wire readback_error;

    response_sender #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) response_transmitter (
        .clk               (clk),
        .rst               (rst),

        .response_valid    (response_valid),
        .response_ack      (response_ack),
        .response_sequence (response_sequence),

        // Ignore readback requests until a complete message
        // is available.
        .readback_request  (router_readback_request &&
                            message_available),

        .message_length    (message_length),

        .memory_address    (readback_address),
        .memory_data       (readback_data),

        .tx                (uart_tx_pin),
        .tx_busy           (response_tx_busy),

        .readback_busy     (readback_busy),
        .readback_done     (readback_done),
        .readback_error    (readback_error),

        .queue_overflow    (response_overflow)
    );

endmodule