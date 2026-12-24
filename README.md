# `rv32im_3d_quadcore`

4-core 3D-stacked **RV32IM** chiplet ASIC RTL & Design Verification suite targeting the **open-source ASIC flow** (Verilator, Yosys, OpenLane / Sky130 / GF180).

## Highlights

- **4 × 32-bit RV32IM Cores** (6-stage pipeline: `IF1 → IF2 → ID → EX → MEM → WB`, full EX/MEM/WB forwarding, load-use stall, iterative mul/div with exact RISC-V corner-case handling, CSRs + `mhartid`, `FENCE`, `FENCE.I`).
- **3D Chiplet Hierarchy**: Two stacked pairs (`core_stack_pair` A = Core 0/1, B = Core 2/3) connected across parameterized registered vertical TSV/D2D elastic links (`d2d_tsv_link`).
- **Private SRAM Tier (per core)**: `16 KB` parameterized (`8 KB` direct-mapped L1I + `8 KB` 2-way set-associative MSI-coherent L1D, backed by `sram_macro_1rw`).
- **Shared Public Cache (L2 LLC)**: `128 KB` parameterized, 4-way set-associative, Tree-PLRU, write-back, inclusive directory-based **MSI** coherence with back-invalidation.
- **Verification Suite**:
  - `dv/sva/coherence_sva.sv` — valid/ready stability, `x0` immutability, protocol-level SWMR invariant checker
  - `dv/verilator/rv32im_iss.hpp` — standalone golden C++ RV32IM reference ISS
  - `dv/verilator/sim_main.cpp` — 7 tests (RV32I ALU/hazards, branches/sub-word LS, RV32M corners, `mhartid`+`FENCE.I` self-modifying code, cache conflict/writeback thrashing, 4-core false sharing on same 16B line, 4-core producer/consumer ring)

## Quick Start (WSL Ubuntu / Linux)

Install open-source tools (if not already installed):

```bash
sudo apt update
sudo apt install -y verilator yosys iverilog g++ make
```

Run verification, lint, and Yosys elaboration check:

```bash
make sim     # Compile & run full Verilator DV suite (7 tests + SVA + coverage)
make waves   # Same, writing wave.vcd for GTKWave
make lint    # Strict Verilator RTL lint
make yosys   # Yosys elaboration & assertion check
```

## Notes on 3.2 GHz & 3D Packaging

- **Sky130 / GF180** close around ~50–150 MHz (see `syn/constraints.sdc`, defaulting to `10.0 ns` / 100 MHz for Sky130). Reaching 3.2 GHz requires an advanced FinFET/GAA node with commercial PDKs/SRAMs.
- Define `SYNTH_BLACKBOX` when swapping `sram_macro_1rw` for generated OpenRAM / foundry SRAM macros in OpenLane.
