`timescale 1ns / 1ps

module uart_rx #(
    parameter integer CLK_FREQ  = 100_000_000,
    parameter integer BAUD_RATE = 115200
)(
    input  wire       clk,
    input  wire       rst,
    input  wire       rx,

    output reg [7:0]  rx_data,
    output reg        rx_done,
    output reg        rx_busy,
    output reg        rx_error
);

    localparam integer CLKS_PER_BIT =
        CLK_FREQ / BAUD_RATE;

    localparam integer HALF_BIT =
        CLKS_PER_BIT / 2;

    localparam [2:0]
        IDLE      = 3'd0,
        START     = 3'd1,
        DATA      = 3'd2,
        STOP      = 3'd3,
        WAIT_HIGH = 3'd4;

    reg [2:0]  state;
    reg [31:0] clk_count;
    reg [2:0]  bit_index;
    reg [7:0]  data_reg;

    // Two-stage synchronizer for the asynchronous RX input.
    (* ASYNC_REG = "TRUE" *) reg rx_meta;
    (* ASYNC_REG = "TRUE" *) reg rx_sync;

    always @(posedge clk) begin
        if (rst) begin
            rx_meta <= 1'b1;
            rx_sync <= 1'b1;
        end
        else begin
            rx_meta <= rx;
            rx_sync <= rx_meta;
        end
    end

    // UART receiver controller.
    always @(posedge clk) begin
        if (rst) begin
            state     <= IDLE;
            clk_count <= 0;
            bit_index <= 0;
            data_reg  <= 0;

            rx_data   <= 0;
            rx_done   <= 1'b0;
            rx_busy   <= 1'b0;
            rx_error  <= 1'b0;
        end
        else begin
            // Both notification signals last one clock cycle.
            rx_done  <= 1'b0;
            rx_error <= 1'b0;

            case (state)

                IDLE: begin
                    rx_busy   <= 1'b0;
                    clk_count <= 0;
                    bit_index <= 0;

                    // A low input may be a start bit.
                    if (rx_sync == 1'b0) begin
                        rx_busy <= 1'b1;
                        state   <= START;
                    end
                end

                START: begin
                    // Check the middle of the start bit.
                    if (clk_count == HALF_BIT - 1) begin
                        clk_count <= 0;

                        if (rx_sync == 1'b0) begin
                            bit_index <= 0;
                            state     <= DATA;
                        end
                        else begin
                            // Short low pulse: false start.
                            rx_busy <= 1'b0;
                            state   <= IDLE;
                        end
                    end
                    else begin
                        clk_count <= clk_count + 1;
                    end
                end

                DATA: begin
                    // Sample the middle of each data bit.
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;

                        data_reg[bit_index] <= rx_sync;

                        if (bit_index == 3'd7) begin
                            state <= STOP;
                        end
                        else begin
                            bit_index <= bit_index + 1'b1;
                        end
                    end
                    else begin
                        clk_count <= clk_count + 1;
                    end
                end

                STOP: begin
                    // Check the middle of the stop bit.
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;

                        if (rx_sync == 1'b1) begin
                            rx_data <= data_reg;
                            rx_done <= 1'b1;
                            rx_busy <= 1'b0;
                            state   <= IDLE;
                        end
                        else begin
                            // Invalid stop bit: reject this byte.
                            // rx_data retains the last valid byte.
                            rx_error <= 1'b1;
                            rx_busy  <= 1'b1;
                            state    <= WAIT_HIGH;
                        end
                    end
                    else begin
                        clk_count <= clk_count + 1;
                    end
                end

                WAIT_HIGH: begin
                    // Avoid repeatedly treating a stuck-low
                    // input as a series of new frames.
                    if (rx_sync == 1'b1) begin
                        rx_busy <= 1'b0;
                        state   <= IDLE;
                    end
                end

                default: begin
                    state     <= IDLE;
                    clk_count <= 0;
                    bit_index <= 0;
                    data_reg  <= 0;
                    rx_busy   <= 1'b0;
                end

            endcase
        end
    end

endmodule