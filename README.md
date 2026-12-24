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
# RV32IM 3D Quad-Core Chiplet ASIC (`rv32im_3d_quadcore`)

A conceptual 3D-stacked, quad-core **RISC-V (RV32IM)** chiplet ASIC architecture featuring a 6-stage in-order pipeline, 192 KB coherent on-chip SRAM hierarchy, directory-based MSI cache coherence over 4-virtual-channel vertical TSV/D2D links, Verilator verification, and OpenLane 2 / OpenROAD Sky130 physical-flow readiness.

**Creator:** Manothej (Built at age 16 in WSL using Verilator & OpenROAD automation tools, AI-assisted RTL/flow workflow)

![RV32IM 3D Quad-Core Chiplet Architecture](docs/architecture_overview.png)

---

## Core Architectural Specifications

| Parameter | Specification |
| :--- | :--- |
| **Chip Name** | RV32IM 3D Quad-Core Chiplet ASIC (`rv32im_3d_quadcore`) |
| **ISA** | RISC-V RV32IM (32-bit Base Integer + Hardware Multiply/Divide) |
| **Core Count** | 4 cores arranged as two 3D-stacked pairs (**Stack A:** Core 0/1, **Stack B:** Core 2/3) |
| **Pipeline Depth** | 6 stages: `IF1 → IF2 → ID → EX → MEM → WB` |
| **Forwarding & Hazards** | Full `EX/MEM/WB → EX` bypass, load-use stall, branch/jump flush, registered SRAM boundaries |
| **RV32M Unit** | Iterative shift-add multiplier + restoring divider (exact div-by-zero & `INT32_MIN / -1` semantics) |
| **CSRs & Traps** | `mhartid` (0–3), `mcycle`/`mcycleh`, `minstret`/`minstreth`, `mstatus`, `mtvec`, `mepc`, `mcause`, `ECALL`/`EBREAK`/`MRET` |
| **Ordering Instructions** | `FENCE` (blocking coherent L1D), `FENCE.I` (1-cycle L1I flush + L2 downgrade) |

---

## Memory, Cache & 3D Chiplet Interconnect

| Subsystem | Default Size | Organization | Notes |
| :--- | :--- | :--- | :--- |
| **Private L1I (per core)** | 8 KB | Direct-mapped, 512 sets × 16 B | 1-CPI streaming hits, 1-cycle `FENCE.I` flush |
| **Private L1D (per core)** | 8 KB | 2-way set-associative, 256 sets × 16 B | Write-back, write-allocate, LRU, MSI coherent |
| **Total Private SRAM / Core** | 16 KB | Middle tier of each core chiplet | 64 KB private SRAM across all 4 cores |
| **Shared Public Cache (L2 LLC)** | 128 KB | 4-way set-associative, 2048 sets × 16 B | Tree-PLRU, write-back, inclusive MSI directory |
| **Total On-Chip SRAM** | 192 KB | `sram_macro_1rw` wrappers | `SYNTH_BLACKBOX` hook for OpenRAM / foundry macros |
| **Cache Line Size** | 16 bytes | 128-bit (4 × 32-bit words) | Single-beat vertical TSV/D2D transfers |
| **Coherence Protocol** | Directory MSI | `I`, `S`, `M` + exact `sharers[3:0]` / `owner[1:0]` | Race-free & deadlock-free decoupled `REQ` buffer |
| **D2D / 3D TSV Links** | 4 Virtual Channels | `REQ`, `FWD`, `PRSP`, `RSP` | Configurable `TSV_LAT_BOT = 1`, `TSV_LAT_TOP = 2` |
| **External Memory Port** | 128-bit | Valid/ready line request + response | Cacheable `0x0000_0000 – 0x7FFF_FFFF` |
| **MMIO Bypass** | 32-bit / core | Uncacheable direct bypass | `0xF000_0000 – 0xFFFF_FFFF` |

---

## Verification Summary (Verilator 5.020)

* **Test Suite:** **12 / 12 tests PASSED**, **0 SVA errors** (SWMR invariant, valid/ready stability, `x0` immutability)
* **Retired Instructions:** Core 0: `1,429` · Core 1: `1,144` · Core 2: `786` · Core 3: `803`
* **Cache Telemetry:** L1D dirty writebacks: `22` · L2 hits: `822` · L2 misses: `166` · L2 evictions: `9`
* **Headline 4-Core Workload:** `full_4core_parallel_dotprod`
  * `partials = [1392, 3568, 6768] + c0(240) = 11968` (exact match)

---

## Target Frequency & Physical Implementation

| Target | Value / Status |
| :--- | :--- |
| **Architectural Target (Concept)** | 3.2 GHz (requires advanced FinFET/GAA node, e.g., 5 nm / 3 nm) |
| **Open-Source PDK Target** | Sky130A (~50–150 MHz, 2D die) / GF180 (~20–100 MHz, 2D die) |
| **Default SDC Constraints** | `rv32im_core`: 15.0 ns (~66 MHz) · Top-level starter: 10.0 ns (100 MHz) |
| **OpenLane 2 Configs** | `syn/openlane_core_config.json` (ready) · `syn/openlane_config.json` (requires SRAM macros) |
| **OpenROAD WSL Flow Validation** | Verified RTL-to-GDSII pipeline on Sky130HD (`gcd` routed reference GDS with tap & filler cells in `gds/`) |

---

## Getting Started (WSL / Ubuntu)

```bash
# Run Verilator simulation suite
make sim

# Inspect physical GDS layout in KLayout
klayout gds/sky130_openroad_flow_check/gcd_sky130hd_routed.gds
## Notes on 3.2 GHz & 3D Packaging

- **Sky130 / GF180** close around ~50–150 MHz (see `syn/constraints.sdc`, defaulting to `10.0 ns` / 100 MHz for Sky130). Reaching 3.2 GHz requires an advanced FinFET/GAA node with commercial PDKs/SRAMs.
- Define `SYNTH_BLACKBOX` when swapping `sram_macro_1rw` for generated OpenRAM / foundry SRAM macros in OpenLane.
