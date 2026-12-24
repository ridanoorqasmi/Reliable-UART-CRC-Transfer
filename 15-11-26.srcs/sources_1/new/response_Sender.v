`timescale 1ns / 1ps

module response_sender #(
    parameter integer CLK_FREQ  = 100_000_000,
    parameter integer BAUD_RATE = 115200
)(
    input wire clk,
    input wire rst,

    // ACK/NACK request from transfer_controller.
    input wire       response_valid,
    input wire       response_ack,
    input wire [7:0] response_sequence,

    // Readback request from the receiver's request logic.
    input wire        readback_request,
    input wire [15:0] message_length,

    // Readback access to stored message.
    output wire [7:0] memory_address,
    input  wire [7:0] memory_data,

    // Shared UART output.
    output wire tx,
    output wire tx_busy,

    // Readback status.
    output wire readback_busy,
    output wire readback_done,
    output wire readback_error,

    // Sticky error: reset clears it.
    output reg queue_overflow
);

    localparam [7:0] ACK_BYTE  = 8'h06;
    localparam [7:0] NACK_BYTE = 8'h15;

    localparam [1:0]
        IDLE          = 2'd0,
        SEND_RESPONSE = 2'd1,
        WAIT_RESPONSE = 2'd2,
        SEND_READBACK = 2'd3;

    reg [1:0] state;

    // Queue for up to four waiting ACK/NACK responses.
    reg [7:0] status_queue [0:3];
    reg [7:0] seq_queue    [0:3];

    reg [1:0] write_ptr;
    reg [1:0] read_ptr;
    reg [2:0] queue_count;

    reg [7:0]  current_status;
    reg [7:0]  current_sequence;
    reg [15:0] current_crc;
    reg [2:0]  byte_index;

    // ACK/NACK side of the UART multiplexer.
    reg       response_tx_start;
    reg [7:0] response_tx_data;

    // Readback side of the UART multiplexer.
    reg        readback_start;
    reg [15:0] readback_length;
    wire       readback_tx_start;
    wire [7:0] readback_tx_data;

    // One pending readback request.
    reg        readback_pending;
    reg [15:0] pending_length;

    wire uart_tx_start;
    wire [7:0] uart_tx_data;
    wire uart_tx_done;

    wire pop_response;
    wire push_response;

    assign pop_response =
        (state == IDLE) && (queue_count != 0);

    assign push_response =
        response_valid &&
        ((queue_count < 4) || pop_response);

    // Only the selected sender controls uart_tx.
    assign uart_tx_start =
        (state == SEND_READBACK)
        ? readback_tx_start
        : response_tx_start;

    assign uart_tx_data =
        (state == SEND_READBACK)
        ? readback_tx_data
        : response_tx_data;

    uart_tx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) uart_transmitter (
        .clk      (clk),
        .rst      (rst),

        .tx_start (uart_tx_start),
        .tx_data  (uart_tx_data),

        .tx       (tx),
        .tx_busy  (tx_busy),
        .tx_done  (uart_tx_done)
    );

    readback_sender readback (
        .clk            (clk),
        .rst            (rst),

        .start          (readback_start),
        .message_length (readback_length),

        .read_address   (memory_address),
        .read_data      (memory_data),

        .tx_start       (readback_tx_start),
        .tx_data        (readback_tx_data),
        .tx_busy        (tx_busy),
        .tx_done        (uart_tx_done),

        .busy           (readback_busy),
        .done           (readback_done),
        .error          (readback_error)
    );

    // CRC-16/IBM-3740 update for one byte.
    function [15:0] crc_update;
        input [15:0] previous_crc;
        input [7:0] next_byte;

        reg [15:0] value;
        integer i;

        begin
            value = previous_crc ^ {next_byte, 8'h00};

            for (i = 0; i < 8; i = i + 1) begin
                if (value[15])
                    value = (value << 1) ^ 16'h1021;
                else
                    value = value << 1;
            end

            crc_update = value;
        end
    endfunction

    // CRC over response status and sequence.
    function [15:0] response_crc;
        input [7:0] status_value;
        input [7:0] sequence_value;

        reg [15:0] value;

        begin
            value = crc_update(16'hFFFF, status_value);
            value = crc_update(value, sequence_value);
            response_crc = value;
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            state             <= IDLE;

            write_ptr         <= 2'd0;
            read_ptr          <= 2'd0;
            queue_count       <= 3'd0;
            queue_overflow    <= 1'b0;

            current_status    <= 8'd0;
            current_sequence  <= 8'd0;
            current_crc       <= 16'd0;
            byte_index        <= 3'd0;

            response_tx_start <= 1'b0;
            response_tx_data  <= 8'd0;

            readback_pending  <= 1'b0;
            pending_length    <= 16'd0;
            readback_length   <= 16'd0;
            readback_start    <= 1'b0;
        end
        else begin
            response_tx_start <= 1'b0;
            readback_start    <= 1'b0;

            // Queue an ACK/NACK request.
            if (push_response) begin
                if (response_ack)
                    status_queue[write_ptr] <= ACK_BYTE;
                else
                    status_queue[write_ptr] <= NACK_BYTE;

                seq_queue[write_ptr] <= response_sequence;
                write_ptr <= write_ptr + 1'b1;
            end

            if (response_valid && !push_response)
                queue_overflow <= 1'b1;

            case ({push_response, pop_response})
                2'b10: queue_count <= queue_count + 1'b1;
                2'b01: queue_count <= queue_count - 1'b1;
                default: queue_count <= queue_count;
            endcase

            // Remember one readback request while a response
            // is being transmitted.
            if (readback_request && !readback_pending &&
                (state != SEND_READBACK)) begin

                readback_pending <= 1'b1;
                pending_length   <= message_length;
            end

            case (state)

                IDLE: begin
                    if (pop_response) begin
                        current_status <= status_queue[read_ptr];
                        current_sequence <= seq_queue[read_ptr];

                        current_crc <= response_crc(
                            status_queue[read_ptr],
                            seq_queue[read_ptr]
                        );

                        read_ptr   <= read_ptr + 1'b1;
                        byte_index <= 3'd0;
                        state      <= SEND_RESPONSE;
                    end

                    // Wait until ACK/NACK requests already in
                    // the queue have been handled.
                    else if (readback_pending &&
                             !response_valid &&
                             !tx_busy) begin

                        readback_length  <= pending_length;
                        readback_pending <= 1'b0;
                        readback_start   <= 1'b1;
                        state            <= SEND_READBACK;
                    end
                end

                SEND_RESPONSE: begin
                    if (!tx_busy) begin
                        case (byte_index)
                            3'd0: response_tx_data <= 8'hA5;
                            3'd1: response_tx_data <= 8'h5A;
                            3'd2: response_tx_data <= current_status;
                            3'd3: response_tx_data <= current_sequence;
                            3'd4: response_tx_data <= current_crc[15:8];
                            3'd5: response_tx_data <= current_crc[7:0];
                            default: response_tx_data <= 8'h00;
                        endcase

                        response_tx_start <= 1'b1;
                        state <= WAIT_RESPONSE;
                    end
                end

                WAIT_RESPONSE: begin
                    if (uart_tx_done) begin
                        if (byte_index == 3'd5) begin
                            state <= IDLE;
                        end
                        else begin
                            byte_index <= byte_index + 1'b1;
                            state <= SEND_RESPONSE;
                        end
                    end
                end

                SEND_READBACK: begin
                    // The readback module has exclusive access
                    // to uart_tx until it finishes.
                    if (readback_done || readback_error)
                        state <= IDLE;
                end

                default: begin
                    state <= IDLE;
                end

            endcase
        end
    end

endmodule