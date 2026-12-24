`timescale 1ns / 1ps

module readback_sender (
    input wire clk,
    input wire rst,

    // Pulse after the FPGA has a complete message and
    // the readback sender has control of uart_tx.
    input wire        start,
    input wire [15:0] message_length,

    // Interface to stored-message memory.
    output reg  [7:0] read_address,
    input  wire [7:0] read_data,

    // Interface to the shared UART transmitter.
    output reg        tx_start,
    output reg  [7:0] tx_data,
    input  wire       tx_busy,
    input  wire       tx_done,

    // Status.
    output reg busy,
    output reg done,
    output reg error
);

    localparam [1:0]
        IDLE      = 2'd0,
        SEND_BYTE = 2'd1,
        WAIT_DONE = 2'd2;

    localparam [2:0]
        MARKER_A5 = 3'd0,
        MARKER_5A = 3'd1,
        TYPE_BYTE = 3'd2,
        LENGTH_H  = 3'd3,
        LENGTH_L  = 3'd4,
        DATA_BYTE = 3'd5,
        CRC_H     = 3'd6,
        CRC_L     = 3'd7;

    reg [1:0] state;
    reg [2:0] field;

    reg [15:0] length_reg;
    reg [8:0]  data_index;
    reg [15:0] crc_reg;

    // Update CRC-16/IBM-3740 with one byte.
    function [15:0] crc_update;
        input [15:0] previous_crc;
        input [7:0]  next_byte;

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

    always @(posedge clk) begin
        if (rst) begin
            state        <= IDLE;
            field        <= MARKER_A5;

            length_reg   <= 16'd0;
            data_index   <= 9'd0;
            crc_reg      <= 16'hFFFF;

            read_address <= 8'd0;

            tx_start     <= 1'b0;
            tx_data      <= 8'd0;

            busy         <= 1'b0;
            done         <= 1'b0;
            error        <= 1'b0;
        end
        else begin
            tx_start <= 1'b0;
            done     <= 1'b0;
            error    <= 1'b0;

            case (state)

                IDLE: begin
                    busy <= 1'b0;

                    if (start) begin
                        if ((message_length >= 16'd1) &&
                            (message_length <= 16'd256)) begin

                            length_reg   <= message_length;
                            data_index   <= 9'd0;
                            read_address <= 8'd0;
                            crc_reg      <= 16'hFFFF;

                            field <= MARKER_A5;
                            busy  <= 1'b1;
                            state <= SEND_BYTE;
                        end
                        else begin
                            error <= 1'b1;
                        end
                    end
                end

                SEND_BYTE: begin
                    if (!tx_busy) begin
                        case (field)

                            MARKER_A5: begin
                                tx_data <= 8'hA5;
                            end

                            MARKER_5A: begin
                                tx_data <= 8'h5A;
                            end

                            TYPE_BYTE: begin
                                tx_data <= 8'h03;
                                crc_reg <= crc_update(
                                    crc_reg, 8'h03
                                );
                            end

                            LENGTH_H: begin
                                tx_data <= length_reg[15:8];
                                crc_reg <= crc_update(
                                    crc_reg, length_reg[15:8]
                                );
                            end

                            LENGTH_L: begin
                                tx_data <= length_reg[7:0];
                                crc_reg <= crc_update(
                                    crc_reg, length_reg[7:0]
                                );
                            end

                            DATA_BYTE: begin
                                tx_data <= read_data;
                                crc_reg <= crc_update(
                                    crc_reg, read_data
                                );
                            end

                            CRC_H: begin
                                tx_data <= crc_reg[15:8];
                            end

                            CRC_L: begin
                                tx_data <= crc_reg[7:0];
                            end

                            default: begin
                                tx_data <= 8'h00;
                            end

                        endcase

                        tx_start <= 1'b1;
                        state    <= WAIT_DONE;
                    end
                end

                WAIT_DONE: begin
                    if (tx_done) begin
                        case (field)

                            MARKER_A5: field <= MARKER_5A;
                            MARKER_5A: field <= TYPE_BYTE;
                            TYPE_BYTE: field <= LENGTH_H;
                            LENGTH_H:  field <= LENGTH_L;
                            LENGTH_L:  field <= DATA_BYTE;

                            DATA_BYTE: begin
                                if ((data_index + 9'd1) ==
                                    length_reg) begin

                                    field <= CRC_H;
                                end
                                else begin
                                    data_index <= data_index + 1'b1;

                                    read_address <=
                                        data_index[7:0] + 1'b1;
                                end
                            end

                            CRC_H: field <= CRC_L;

                            CRC_L: begin
                                busy  <= 1'b0;
                                done  <= 1'b1;
                                state <= IDLE;
                            end

                            default: begin
                                busy  <= 1'b0;
                                error <= 1'b1;
                                state <= IDLE;
                            end

                        endcase

                        if (field != CRC_L)
                            state <= SEND_BYTE;
                    end
                end

                default: begin
                    state <= IDLE;
                    busy  <= 1'b0;
                    error <= 1'b1;
                end

            endcase
        end
    end

endmodule