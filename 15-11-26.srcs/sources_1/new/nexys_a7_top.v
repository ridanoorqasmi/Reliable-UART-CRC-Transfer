`timescale 1ns / 1ps
module nexys_a7_top (
    // Nexys A7 system clock.
    input wire clk_100mhz,
    // Active-high reset button.
    input wire reset_btn,
    // USB-UART connection.
    input  wire uart_rx,
    output wire uart_tx,
    // Status LEDs.
    output wire led_active,
    output reg  led_complete,
    output wire led_overflow
);
    // -------------------------------------------------------
    // Synchronize the reset button to the 100 MHz clock.
    //
    // Reset asserts asynchronously and is released
    // synchronously after two clock edges.
    // -------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg reset_sync_1;
    (* ASYNC_REG = "TRUE" *) reg reset_sync_2;
    always @(posedge clk_100mhz or posedge reset_btn) begin
        if (reset_btn) begin
            reset_sync_1 <= 1'b1;
            reset_sync_2 <= 1'b1;
        end
        else begin
            reset_sync_1 <= 1'b0;
            reset_sync_2 <= reset_sync_1;
        end
    end
    wire system_reset;
    assign system_reset = reset_sync_2;
    // -------------------------------------------------------
    // Receiver status signals
    // -------------------------------------------------------

    wire        transfer_active;
    wire        message_complete;
    wire [15:0] message_length;
    wire [15:0] bytes_received;
    wire        response_overflow;

    // The receiver has an external memory read port for
    // simulation. The board uses UART readback instead.
    wire [7:0] unused_read_data;

    // -------------------------------------------------------
    // Integrated reliable receiver
    // -------------------------------------------------------

    reliable_receiver #(
        .CLK_FREQ       (100_000_000),
        .BAUD_RATE      (115200),
        .TIMEOUT_CYCLES (10_000_000)
    ) receiver (
        .clk               (clk_100mhz),
        .rst               (system_reset),

        .uart_rx_pin       (uart_rx),
        .uart_tx_pin       (uart_tx),

        .read_address      (8'd0),
        .read_data         (unused_read_data),

        .transfer_active   (transfer_active),
        .message_complete  (message_complete),
        .message_length    (message_length),
        .bytes_received    (bytes_received),

        .response_overflow (response_overflow)
    );

    // -------------------------------------------------------
    // LED indicators
    // -------------------------------------------------------

    // ON while a message transfer is active.
    assign led_active = transfer_active;

    // ON if the response queue overflows.
    // It remains on until reset.
    assign led_overflow = response_overflow;

    // Completion is a one-clock pulse inside the receiver.
    // Keep this LED on so it is visible to a person.
    always @(posedge clk_100mhz) begin
        if (system_reset)
            led_complete <= 1'b0;

        else if (message_complete)
            led_complete <= 1'b1;

        else if (transfer_active)
            led_complete <= 1'b0;
    end

endmodule