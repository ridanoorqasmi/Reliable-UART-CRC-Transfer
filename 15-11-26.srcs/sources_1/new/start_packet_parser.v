`timescale 1ns / 1ps

module start_packet_parser #(
    // 100 ms at a 100 MHz clock.
    // Testbench can override this with a smaller value.
    parameter integer TIMEOUT_CYCLES = 10_000_000
)(
    input  wire        clk,
    input  wire        rst,

    // Byte input from the UART receiver.
    input  wire [7:0]  byte_in,
    input  wire        byte_valid,
    input  wire        uart_error,

    // Valid START packet notification.
    output reg         start_valid,
    output reg [15:0]  message_length,

    // Invalid or incomplete packet notification.
    output reg         packet_error
);

    localparam [3:0]
        FIND_A5   = 4'd0,
        FIND_5A   = 4'd1,
        GET_TYPE  = 4'd2,
        GET_SEQ   = 4'd3,
        GET_LEN_H = 4'd4,
        GET_LEN_L = 4'd5,
        GET_CRC_H = 4'd6,
        GET_CRC_L = 4'd7,
        CHECK     = 4'd8;

    reg [3:0] state;

    reg [15:0] length_reg;
    reg [15:0] received_crc;

    reg [31:0] timeout_count;

    // Signals connected to our existing crc16 module.
    reg        crc_clear;
    reg        crc_data_valid;
    reg [7:0]  crc_data_in;

    wire [15:0] calculated_crc;


    crc16 crc_unit (
        .clk        (clk),
        .rst        (rst),
        .crc_clear  (crc_clear),
        .data_valid (crc_data_valid),
        .data_in    (crc_data_in),
        .crc_out    (calculated_crc)
    );


    always @(posedge clk) begin
        if (rst) begin
            state          <= FIND_A5;
            length_reg     <= 0;
            received_crc   <= 0;
            timeout_count  <= 0;

            crc_clear      <= 0;
            crc_data_valid <= 0;
            crc_data_in    <= 0;

            start_valid    <= 0;
            message_length <= 0;
            packet_error   <= 0;
        end
        else begin
            // These signals are normally low.
            // They pulse for one clock when needed.
            start_valid    <= 1'b0;
            packet_error   <= 1'b0;
            crc_clear      <= 1'b0;
            crc_data_valid <= 1'b0;

            // A UART framing error aborts the partial frame.
            if (uart_error) begin
                state         <= FIND_A5;
                timeout_count <= 0;
                packet_error  <= 1'b1;
            end

            // CHECK is an internal state; it doesn't wait
            // for another UART byte.
            else if (state == CHECK) begin
                timeout_count <= 0;

                if ((calculated_crc == received_crc) &&
                    (length_reg >= 16'd1) &&
                    (length_reg <= 16'd256)) begin

                    message_length <= length_reg;
                    start_valid    <= 1'b1;
                end
                else begin
                    packet_error <= 1'b1;
                end

                state <= FIND_A5;
            end

            // Abort an incomplete frame after a long gap.
            else if ((state != FIND_A5) &&
                     (timeout_count >= TIMEOUT_CYCLES - 1) &&
                     !byte_valid) begin

                state         <= FIND_A5;
                timeout_count <= 0;
                packet_error  <= 1'b1;
            end

            else begin
                if (byte_valid)
                    timeout_count <= 0;
                else if (state != FIND_A5)
                    timeout_count <= timeout_count + 1;
                else
                    timeout_count <= 0;

                if (byte_valid) begin
                    case (state)

                        FIND_A5: begin
                            if (byte_in == 8'hA5)
                                state <= FIND_5A;
                        end

                        FIND_5A: begin
                            if (byte_in == 8'h5A) begin
                                // Begin CRC for this frame.
                                crc_clear <= 1'b1;
                                state     <= GET_TYPE;
                            end
                            else if (byte_in == 8'hA5) begin
                                // This could start a new marker.
                                state <= FIND_5A;
                            end
                            else begin
                                state <= FIND_A5;
                            end
                        end

                        GET_TYPE: begin
                            if (byte_in == 8'h02) begin
                                crc_data_in    <= byte_in;
                                crc_data_valid <= 1'b1;
                                state          <= GET_SEQ;
                            end
                            else begin
                                packet_error <= 1'b1;
                                state        <= FIND_A5;
                            end
                        end

                        GET_SEQ: begin
                            if (byte_in == 8'hFF) begin
                                crc_data_in    <= byte_in;
                                crc_data_valid <= 1'b1;
                                state          <= GET_LEN_H;
                            end
                            else begin
                                packet_error <= 1'b1;
                                state        <= FIND_A5;
                            end
                        end

                        GET_LEN_H: begin
                            length_reg[15:8] <= byte_in;

                            crc_data_in    <= byte_in;
                            crc_data_valid <= 1'b1;

                            state <= GET_LEN_L;
                        end

                        GET_LEN_L: begin
                            length_reg[7:0] <= byte_in;

                            crc_data_in    <= byte_in;
                            crc_data_valid <= 1'b1;

                            state <= GET_CRC_H;
                        end

                        GET_CRC_H: begin
                            received_crc[15:8] <= byte_in;
                            state <= GET_CRC_L;
                        end

                        GET_CRC_L: begin
                            received_crc[7:0] <= byte_in;

                            // Compare on the next clock, once
                            // the complete CRC has been stored.
                            state <= CHECK;
                        end

                        default: begin
                            state        <= FIND_A5;
                            packet_error <= 1'b1;
                        end

                    endcase
                end
            end
        end
    end

endmodule