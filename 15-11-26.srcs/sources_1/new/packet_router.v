`timescale 1ns / 1ps

module packet_router #(
    parameter integer TIMEOUT_CYCLES = 10_000_000
)(
    input wire clk,
    input wire rst,

    // Inputs from uart_rx.
    input wire [7:0] rx_data,
    input wire       rx_done,
    input wire       rx_error,

    // Byte stream to START parser.
    output reg [7:0] start_byte,
    output reg       start_byte_valid,
    output reg       start_uart_error,

    // Byte stream to DATA parser.
    output reg [7:0] data_byte,
    output reg       data_byte_valid,
    output reg       data_uart_error,

    // Completion signals from START parser.
    input wire start_valid,
    input wire start_packet_error,

    // Completion signals from DATA parser.
    input wire data_packet_valid,
    input wire data_packet_error,

    // Router error notification.
    output reg router_error,

    // Valid readback-request notification.
    output reg readback_request
);

    localparam [3:0]
        FIND_A5   = 4'd0,
        FIND_5A   = 4'd1,
        GET_TYPE  = 4'd2,
        SEND_A5   = 4'd3,
        SEND_5A   = 4'd4,
        SEND_TYPE = 4'd5,
        FORWARD   = 4'd6,

        READ_SEQ   = 4'd7,
        READ_LEN_H = 4'd8,
        READ_LEN_L = 4'd9,
        READ_CRC_H = 4'd10,
        READ_CRC_L = 4'd11;

    reg [3:0] state;

    // 0 = START parser.
    // 1 = DATA parser.
    reg selected_data;

    reg [31:0] timeout_count;

    always @(posedge clk) begin
        if (rst) begin
            state             <= FIND_A5;
            selected_data     <= 1'b0;
            timeout_count     <= 32'd0;

            start_byte        <= 8'd0;
            start_byte_valid  <= 1'b0;
            start_uart_error  <= 1'b0;

            data_byte         <= 8'd0;
            data_byte_valid   <= 1'b0;
            data_uart_error   <= 1'b0;

            router_error      <= 1'b0;
            readback_request  <= 1'b0;
        end
        else begin
            // One-clock notification pulses.
            start_byte_valid <= 1'b0;
            start_uart_error <= 1'b0;

            data_byte_valid  <= 1'b0;
            data_uart_error  <= 1'b0;

            router_error     <= 1'b0;
            readback_request <= 1'b0;

            case (state)

                FIND_A5: begin
                    timeout_count <= 32'd0;

                    if (rx_error) begin
                        router_error <= 1'b1;
                    end
                    else if (rx_done &&
                             rx_data == 8'hA5) begin
                        state <= FIND_5A;
                    end
                end

                FIND_5A: begin
                    if (rx_error) begin
                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else if (rx_done) begin
                        timeout_count <= 32'd0;

                        if (rx_data == 8'h5A) begin
                            state <= GET_TYPE;
                        end
                        else if (rx_data == 8'hA5) begin
                            // Latest A5 may begin a marker.
                            state <= FIND_5A;
                        end
                        else begin
                            state <= FIND_A5;
                        end
                    end

                    else if (timeout_count >=
                             TIMEOUT_CYCLES - 1) begin

                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else begin
                        timeout_count <= timeout_count + 1'b1;
                    end
                end

                GET_TYPE: begin
                    if (rx_error) begin
                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else if (rx_done) begin
                        timeout_count <= 32'd0;

                        if (rx_data == 8'h02) begin
                            // START packet.
                            selected_data <= 1'b0;
                            state <= SEND_A5;
                        end

                        else if (rx_data == 8'h01) begin
                            // DATA packet.
                            selected_data <= 1'b1;
                            state <= SEND_A5;
                        end

                        else if (rx_data == 8'h04) begin
                            // Readback request.
                            state <= READ_SEQ;
                        end

                        else begin
                            router_error <= 1'b1;
                            state <= FIND_A5;
                        end
                    end

                    else if (timeout_count >=
                             TIMEOUT_CYCLES - 1) begin

                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else begin
                        timeout_count <= timeout_count + 1'b1;
                    end
                end

                // Replay A5 to the selected parser.
                SEND_A5: begin
                    if (rx_error || rx_done) begin
                        // A new byte arrived before the saved
                        // header could be replayed.
                        router_error <= 1'b1;

                        if (selected_data)
                            data_uart_error <= 1'b1;
                        else
                            start_uart_error <= 1'b1;

                        state <= FIND_A5;
                    end

                    else begin
                        if (selected_data) begin
                            data_byte       <= 8'hA5;
                            data_byte_valid <= 1'b1;
                        end
                        else begin
                            start_byte       <= 8'hA5;
                            start_byte_valid <= 1'b1;
                        end

                        state <= SEND_5A;
                    end
                end

                // Replay 5A to the selected parser.
                SEND_5A: begin
                    if (rx_error || rx_done) begin
                        router_error <= 1'b1;

                        if (selected_data)
                            data_uart_error <= 1'b1;
                        else
                            start_uart_error <= 1'b1;

                        state <= FIND_A5;
                    end

                    else begin
                        if (selected_data) begin
                            data_byte       <= 8'h5A;
                            data_byte_valid <= 1'b1;
                        end
                        else begin
                            start_byte       <= 8'h5A;
                            start_byte_valid <= 1'b1;
                        end

                        state <= SEND_TYPE;
                    end
                end

                // Replay the type byte.
                SEND_TYPE: begin
                    if (rx_error || rx_done) begin
                        router_error <= 1'b1;

                        if (selected_data)
                            data_uart_error <= 1'b1;
                        else
                            start_uart_error <= 1'b1;

                        state <= FIND_A5;
                    end

                    else begin
                        if (selected_data) begin
                            data_byte       <= 8'h01;
                            data_byte_valid <= 1'b1;
                        end
                        else begin
                            start_byte       <= 8'h02;
                            start_byte_valid <= 1'b1;
                        end

                        state <= FORWARD;
                    end
                end

                // Forward remaining bytes to the selected parser.
                FORWARD: begin
                    if (rx_error) begin
                        if (selected_data)
                            data_uart_error <= 1'b1;
                        else
                            start_uart_error <= 1'b1;
                    end

                    else if (selected_data &&
                             (data_packet_valid ||
                              data_packet_error)) begin
                        state <= FIND_A5;
                    end

                    else if (!selected_data &&
                             (start_valid ||
                              start_packet_error)) begin
                        state <= FIND_A5;
                    end

                    else if (rx_done) begin
                        if (selected_data) begin
                            data_byte       <= rx_data;
                            data_byte_valid <= 1'b1;
                        end
                        else begin
                            start_byte       <= rx_data;
                            start_byte_valid <= 1'b1;
                        end
                    end
                end

                // Fixed readback request:
                //
                // A5 5A 04 FF 00 00 81 52
                //
                // 81 52 is the CRC over 04 FF 00 00.
                READ_SEQ,
                READ_LEN_H,
                READ_LEN_L,
                READ_CRC_H,
                READ_CRC_L: begin

                    if (rx_error) begin
                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else if (rx_done) begin
                        timeout_count <= 32'd0;

                        case (state)

                            READ_SEQ: begin
                                if (rx_data == 8'hFF)
                                    state <= READ_LEN_H;
                                else begin
                                    router_error <= 1'b1;
                                    state <= FIND_A5;
                                end
                            end

                            READ_LEN_H: begin
                                if (rx_data == 8'h00)
                                    state <= READ_LEN_L;
                                else begin
                                    router_error <= 1'b1;
                                    state <= FIND_A5;
                                end
                            end

                            READ_LEN_L: begin
                                if (rx_data == 8'h00)
                                    state <= READ_CRC_H;
                                else begin
                                    router_error <= 1'b1;
                                    state <= FIND_A5;
                                end
                            end

                            READ_CRC_H: begin
                                if (rx_data == 8'h81)
                                    state <= READ_CRC_L;
                                else begin
                                    router_error <= 1'b1;
                                    state <= FIND_A5;
                                end
                            end

                            READ_CRC_L: begin
                                if (rx_data == 8'h52)
                                    readback_request <= 1'b1;
                                else
                                    router_error <= 1'b1;

                                state <= FIND_A5;
                            end

                            default: begin
                                router_error <= 1'b1;
                                state <= FIND_A5;
                            end

                        endcase
                    end

                    else if (timeout_count >=
                             TIMEOUT_CYCLES - 1) begin

                        router_error  <= 1'b1;
                        timeout_count <= 32'd0;
                        state         <= FIND_A5;
                    end

                    else begin
                        timeout_count <= timeout_count + 1'b1;
                    end
                end

                default: begin
                    state        <= FIND_A5;
                    router_error <= 1'b1;
                end

            endcase
        end
    end

endmodule