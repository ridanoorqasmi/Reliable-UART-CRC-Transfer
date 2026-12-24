`timescale 1ns / 1ps

module crc16 (
    input  wire        clk,
    input  wire        rst,

    input  wire        crc_clear,
    input  wire        data_valid,
    input  wire [7:0]  data_in,

    output reg  [15:0] crc_out
);

    // CRC-16/IBM-3740 settings:
    // Polynomial:     0x1021
    // Initial value:  0xFFFF
    // Reflection:     disabled
    // Final XOR:      0x0000

    localparam [15:0] POLYNOMIAL = 16'h1021;
    localparam [15:0] INITIAL_CRC = 16'hFFFF;


    // Calculate the updated CRC for one byte.
    function [15:0] update_crc;
        input [15:0] current_crc;
        input [7:0]  data_byte;

        reg [15:0] next_crc;
        integer i;

        begin
            // Place the incoming byte in the upper
            // eight bits and XOR it with the CRC.
            next_crc = current_crc ^ {data_byte, 8'h00};

            // Process the eight bits, MSB first.
            for (i = 0; i < 8; i = i + 1) begin
                if (next_crc[15] == 1'b1)
                    next_crc =
                        (next_crc << 1) ^ POLYNOMIAL;
                else
                    next_crc = next_crc << 1;
            end

            update_crc = next_crc;
        end
    endfunction


    // Update the CRC register on a rising clock edge.
    always @(posedge clk) begin
        if (rst) begin
            crc_out <= INITIAL_CRC;
        end
        else if (crc_clear) begin
            crc_out <= INITIAL_CRC;
        end
        else if (data_valid) begin
            crc_out <= update_crc(crc_out, data_in);
        end
    end

endmodule