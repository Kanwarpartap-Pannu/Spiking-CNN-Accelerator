// number format, channels and time steps written by model/export_rtl.py: Q8.4 (12-bit datapath, 4-bit weights)
// included by snn_top, fpga_top and the testbenches; re-run the export to change it
`ifndef SNN_FIXED_POINT_SVH
`define SNN_FIXED_POINT_SVH
`define SNN_DWIDTH 12
`define SNN_FRAC 4
`define SNN_WWIDTH 4
`define SNN_CH 16
`define SNN_NUM_STEPS 2
`endif
