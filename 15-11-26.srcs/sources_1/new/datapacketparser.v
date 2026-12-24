`timescale 1ns / 1ps

module data_packet_parser #(
    // 100 ms at 100 MHz.
    // Testbench can override this with a smaller value.
    parameter integer TIMEOUT_CYCLES = 10_000_000
)(
    input  wire         clk,
    input  wire         rst,

    // Byte input from UART or a testbench.
    input  wire [7:0]   byte_in,
    input  wire         byte_valid,
    input  wire         uart_error,

    // Valid DATA packet notification.
    output reg          data_packet_valid,
    output reg [7:0]    sequence_number,
    output reg [7:0]    data_length,

    // Payload byte 0 is in bits [127:120],
    // byte 1 in [119:112], and so on.
    output reg [127:0]  payload,

    // Invalid or incomplete DATA packet notification.
    output reg          packet_error
);

    localparam [3:0]
        FIND_A5     = 4'd0,
        FIND_5A     = 4'd1,
        GET_TYPE    = 4'd2,
        GET_SEQ     = 4'd3,
        GET_LENGTH  = 4'd4,
        GET_PAYLOAD = 4'd5,
        GET_CRC_H   = 4'd6,
        GET_CRC_L   = 4'd7,
        CHECK       = 4'd8;

    reg [3:0] state;

    // Temporary registers hold a packet while it is checked.
    reg [7:0]   sequence_reg;
    reg [7:0]   length_reg;
    reg [127:0] payload_reg;
    reg [15:0]  received_crc;
    reg [4:0]   payload_count;

    reg [31:0] timeout_count;

    // Interface to the existing CRC module.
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
            state             <= FIND_A5;
            sequence_reg      <= 8'd0;
            length_reg        <= 8'd0;
            payload_reg       <= 128'd0;
            received_crc      <= 16'd0;
            payload_count     <= 5'd0;
            timeout_count     <= 32'd0;

            crc_clear         <= 1'b0;
            crc_data_valid    <= 1'b0;
            crc_data_in       <= 8'd0;

            data_packet_valid <= 1'b0;
            sequence_number   <= 8'd0;
            data_length       <= 8'd0;
            payload           <= 128'd0;
            packet_error      <= 1'b0;
        end
        else begin
            // Default: these outputs are one-clock pulses.
            data_packet_valid <= 1'b0;
            packet_error      <= 1'b0;

            // CRC controls also default low.
            crc_clear         <= 1'b0;
            crc_data_valid    <= 1'b0;

            // A UART framing error aborts the current packet.
            if (uart_error) begin
                state         <= FIND_A5;
                timeout_count <= 32'd0;
                packet_error  <= 1'b1;
            end

            // CRC comparison happens after both CRC bytes arrive.
            else if (state == CHECK) begin
                timeout_count <= 32'd0;

                if ((calculated_crc == received_crc) &&
                    (length_reg >= 8'd1) &&
                    (length_reg <= 8'd16)) begin

                    sequence_number   <= sequence_reg;
                    data_length       <= length_reg;
                    payload           <= payload_reg;
                    data_packet_valid <= 1'b1;
                end
                else begin
                    packet_error <= 1'b1;
                end

                state <= FIND_A5;
            end

            // Abort a partial packet if bytes stop arriving.
            else if ((state != FIND_A5) &&
                     (timeout_count >= TIMEOUT_CYCLES - 1) &&
                     !byte_valid) begin

                state         <= FIND_A5;
                timeout_count <= 32'd0;
                packet_error  <= 1'b1;
            end

            else begin
                if (byte_valid)
                    timeout_count <= 32'd0;
                else if (state != FIND_A5)
                    timeout_count <= timeout_count + 1'b1;
                else
                    timeout_count <= 32'd0;

                if (byte_valid) begin
                    case (state)

                        FIND_A5: begin
                            if (byte_in == 8'hA5)
                                state <= FIND_5A;
                        end

                        FIND_5A: begin
                            if (byte_in == 8'h5A) begin
                                crc_clear <= 1'b1;
                                state     <= GET_TYPE;
                            end
                            else if (byte_in == 8'hA5) begin
                                // The latest A5 may start a new marker.
                                state <= FIND_5A;
                            end
                            else begin
                                state <= FIND_A5;
                            end
                        end

                        GET_TYPE: begin
                            if (byte_in == 8'h01) begin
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
                            sequence_reg   <= byte_in;
                            crc_data_in    <= byte_in;
                            crc_data_valid <= 1'b1;
                            state          <= GET_LENGTH;
                        end

                        GET_LENGTH: begin
                            length_reg     <= byte_in;
                            payload_count  <= 5'd0;
                            payload_reg    <= 128'd0;

                            crc_data_in    <= byte_in;
                            crc_data_valid <= 1'b1;

                            state <= GET_PAYLOAD;
                        end

                        GET_PAYLOAD: begin
                            // Shift each byte into the payload register.
                            payload_reg <= {payload_reg[119:0], byte_in};

                            crc_data_in    <= byte_in;
                            crc_data_valid <= 1'b1;

                            if (payload_count == 5'd15) begin
                                state <= GET_CRC_H;
                            end
                            else begin
                                payload_count <= payload_count + 1'b1;
                            end
                        end

                        GET_CRC_H: begin
                            received_crc[15:8] <= byte_in;
                            state <= GET_CRC_L;
                        end

                        GET_CRC_L: begin
                            received_crc[7:0] <= byte_in;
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