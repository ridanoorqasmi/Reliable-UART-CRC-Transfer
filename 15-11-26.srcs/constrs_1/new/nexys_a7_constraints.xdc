## 100 MHz board clock
set_property -dict { PACKAGE_PIN E3 IOSTANDARD LVCMOS33 } [get_ports {clk_100mhz}]
create_clock -name sys_clk -period 10.000 [get_ports {clk_100mhz}]

## Center button: active-high reset
set_property -dict { PACKAGE_PIN N17 IOSTANDARD LVCMOS33 } [get_ports {reset_btn}]

## USB-UART
## Laptop -> FPGA receiver
set_property -dict { PACKAGE_PIN C4 IOSTANDARD LVCMOS33 } [get_ports {uart_rx}]

## FPGA transmitter -> laptop
set_property -dict { PACKAGE_PIN D4 IOSTANDARD LVCMOS33 } [get_ports {uart_tx}]

## Status LEDs
## LED 0: transfer active
set_property -dict { PACKAGE_PIN H17 IOSTANDARD LVCMOS33 } [get_ports {led_active}]

## LED 1: message complete
set_property -dict { PACKAGE_PIN K15 IOSTANDARD LVCMOS33 } [get_ports {led_complete}]

## LED 2: response queue overflow
set_property -dict { PACKAGE_PIN J13 IOSTANDARD LVCMOS33 } [get_ports {led_overflow}]