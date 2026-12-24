# ============================================================================
# Makefile for rv32im_3d_quadcore (Verilator + Yosys + OpenLane starter)
# ============================================================================

VERILATOR ?= verilator
YOSYS     ?= yosys

RTL_FILES := $(shell grep -v '^\#' syn/filelist.f | grep -v '^$$')
SV_TB     := dv/sva/coherence_sva.sv dv/tb/tb_top.sv
CPP_TB    := dv/verilator/sim_main.cpp

BUILD_DIR := obj_dir
SIM_BIN   := $(BUILD_DIR)/Vtb_top

VERILATOR_FLAGS := --cc --exe --build --build-jobs 4 --trace \
  -Wno-WIDTH -Wno-UNUSED -Wno-MULTIDRIVEN -Wno-PINCONNECTEMPTY \
  --top-module tb_top \
  -CFLAGS "-std=c++17 -O2 -I$(CURDIR)/dv/verilator"

.PHONY: all sim waves lint yosys clean

all: sim

sim: $(SIM_BIN)
	./$(SIM_BIN)

waves: $(SIM_BIN)
	./$(SIM_BIN) +vcd

$(SIM_BIN): $(RTL_FILES) $(SV_TB) $(CPP_TB) dv/verilator/rv32im_iss.hpp
	$(VERILATOR) $(VERILATOR_FLAGS) $(RTL_FILES) $(SV_TB) $(CPP_TB)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME --top-module asic_3d_quadcore_top $(RTL_FILES)

yosys:
	$(YOSYS) -s syn/yosys_lint.ys

clean:
	rm -rf $(BUILD_DIR) wave.vcd
