
SHELL := /bin/bash

# Memory Paramters 
TEST 				?= test1
# testbench to build and run: sys_top_tb (whole system), snn_top_tb (snn_top alone)
# or fpga_top_tb (UART: MNIST images one by one, also: make uart)
TOP 				?= sys_top_tb


VERILATOR_FLAGS = \
	-Iutils \
	-Iutils/export \
	-Isim \
	-I$(UVM_HOME)/src \
	-Itb


# Lint only mode to check for errors and warnings 
lint:
	verilator --lint-only $(VERILATOR_FLAGS) -f sim/verilator.f 2>&1 | grep '^%Error'

lint-all:
	verilator --lint-only $(VERILATOR_FLAGS) -f sim/verilator.f 


run: 
	verilator --binary $(VERILATOR_FLAGS) --top-module $(TOP) -f sim/verilator.f 
	./obj_dir/V$(TOP) $(if $(WAVE),+wave)
# UART test: send the exported MNIST batch to fpga_top one image at a time
# (add WAVE=1 to also write sim/fpga_top_tb.vcd)
uart:
	$(MAKE) run TOP=fpga_top_tb

# Co-simulation: fpga_top behind a virtual serial port, driven by host/snn_host.py
#   make cosim        start the simulated FPGA, then run the host script in another
#                     terminal:  python ../host/snn_host.py --port auto
#   make cosim-test   both together: N images (default 10), checked against the golden model
COSIM_DIR = obj_cosim
N        ?= 10

cosim-build:
	verilator --binary $(VERILATOR_FLAGS) --top-module cosim_tb -f sim/verilator.f tb/cosim_tb.sv tb/cosim_pty.c --Mdir $(COSIM_DIR)

cosim: cosim-build
	rm -f sim/cosim_port.txt
	./$(COSIM_DIR)/Vcosim_tb $(if $(WAVE),+wave)

cosim-test: cosim-build
	rm -f sim/cosim_port.txt
	./$(COSIM_DIR)/Vcosim_tb +max_images=$(N) +idle_s=120 & SIM=$$!; \
	python ../host/snn_host.py --port auto --count $(N) --check; RC=$$?; \
	wait $$SIM; exit $$RC

# Pulling up Waveforms with saved scopes 
wave: 
	gtkwave sim/$(TOP).vcd sim/$(TOP).gtkw

# Clean workspace 
clean:
	rm -rf obj_dir $(COSIM_DIR) sim/cosim_port.txt
