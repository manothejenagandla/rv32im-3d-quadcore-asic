// ============================================================================
// File: asic_3d_quadcore_top.sv
// Project: rv32im_3d_quadcore
// Description: Top-level 4-Core 3D-Stacked RV32IM Chiplet ASIC
//              - Stack A: Core Chiplet 0 + Core Chiplet 1 (each 16 KB private L1)
//              - Stack B: Core Chiplet 2 + Core Chiplet 3 (each 16 KB private L1)
//              - 4-Channel D2D/TSV NoC Router
//              - Shared Public Cache: 128 KB 4-way Inclusive MSI Directory L2 LLC
//              - External 128-bit main-memory line interface + per-core MMIO
// ============================================================================

module asic_3d_quadcore_top
  import soc_pkg::*;
#(
  parameter int L1I_BYTES   = 8192,    // 8 KB L1I per core
  parameter int L1D_BYTES   = 8192,    // 8 KB L1D per core (16 KB private SRAM/core)
  parameter int L2_BYTES    = 131072,  // 128 KB shared public cache (LLC)
  parameter int TSV_LAT_BOT = 1,
  parameter int TSV_LAT_TOP = 2
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic [31:0]            boot_addr,

  // External Main Memory Interface (128-bit cache-line bus)
  output logic                   mem_req_valid,
  output logic                   mem_req_we,
  output logic [LINE_ADDR_W-1:0] mem_req_addr,
  output logic [LINE_BITS-1:0]   mem_req_wdata,
  input  logic                   mem_req_ready,
  input  logic                   mem_rsp_valid,
  input  logic [LINE_BITS-1:0]   mem_rsp_rdata,

  // Per-Core Uncacheable MMIO Bypass Ports
  output logic [3:0]             mmio_req_valid,
  output logic [3:0]             mmio_req_we,
  output logic [31:0]            mmio_req_addr  [0:3],
  output logic [31:0]            mmio_req_wdata [0:3],
  output logic [3:0]             mmio_req_be    [0:3],
  input  logic [3:0]             mmio_req_ready,
  input  logic [3:0]             mmio_rsp_valid,
  input  logic [31:0]            mmio_rsp_rdata [0:3],

  // Status & Performance Counters
  output logic [3:0]             halted_o,
  output logic [3:0]             perf_l1d_hit_o,
  output logic [3:0]             perf_l1d_miss_o,
  output logic [3:0]             perf_l1d_wb_o,
  output logic                   perf_l2_hit_o,
  output logic                   perf_l2_miss_o,
  output logic                   perf_l2_evict_o,

  // Per-Core Retire Trace (for DV Scoreboard & Golden ISS)
  output logic [3:0]             rvfi_valid,
  output logic [31:0]            rvfi_pc        [0:3],
  output logic [31:0]            rvfi_insn      [0:3],
  output logic [3:0]             rvfi_rd_we,
  output logic [4:0]             rvfi_rd_addr   [0:3],
  output logic [31:0]            rvfi_rd_wdata  [0:3],
  output logic [3:0]             rvfi_mem_we,
  output logic [3:0]             rvfi_mem_re,
  output logic [31:0]            rvfi_mem_addr  [0:3],
  output logic [31:0]            rvfi_mem_wdata [0:3],
  output logic [3:0]             rvfi_mem_be    [0:3],
  output logic [3:0]             rvfi_trap
);

  // Chiplet <-> Router bundles
  logic [3:0]             c_req_valid, c_req_ready;
  logic [2:0]             c_req_cmd   [0:3];
  logic [LINE_ADDR_W-1:0] c_req_addr  [0:3];
  logic [LINE_BITS-1:0]   c_req_data  [0:3];

  logic [3:0]             c_fwd_valid, c_fwd_ready;
  logic [1:0]             c_fwd_cmd   [0:3];
  logic [LINE_ADDR_W-1:0] c_fwd_addr  [0:3];

  logic [3:0]             c_prsp_valid, c_prsp_ready;
  logic [1:0]             c_prsp_cmd  [0:3];
  logic [LINE_ADDR_W-1:0] c_prsp_addr [0:3];
  logic [LINE_BITS-1:0]   c_prsp_data [0:3];

  logic [3:0]             c_rsp_valid, c_rsp_ready;
  logic [2:0]             c_rsp_cmd   [0:3];
  logic [LINE_ADDR_W-1:0] c_rsp_addr  [0:3];
  logic [LINE_BITS-1:0]   c_rsp_data  [0:3];

  // Router <-> L2 bundles
  logic                   l2_req_valid, l2_req_ready;
  logic [2:0]             l2_req_cmd;
  logic [LINE_ADDR_W-1:0] l2_req_addr;
  logic [LINE_BITS-1:0]   l2_req_data;
  logic [CORE_ID_W-1:0]   l2_req_src;

  logic                   l2_fwd_valid, l2_fwd_ready;
  logic [1:0]             l2_fwd_cmd;
  logic [LINE_ADDR_W-1:0] l2_fwd_addr;
  logic [CORE_ID_W-1:0]   l2_fwd_dst;

  logic                   l2_prsp_valid, l2_prsp_ready;
  logic [1:0]             l2_prsp_cmd;
  logic [LINE_ADDR_W-1:0] l2_prsp_addr;
  logic [LINE_BITS-1:0]   l2_prsp_data;
  logic [CORE_ID_W-1:0]   l2_prsp_src;

  logic                   l2_rsp_valid, l2_rsp_ready;
  logic [2:0]             l2_rsp_cmd;
  logic [LINE_ADDR_W-1:0] l2_rsp_addr;
  logic [LINE_BITS-1:0]   l2_rsp_data;
  logic [CORE_ID_W-1:0]   l2_rsp_dst;

  // Stack A (Core 0 + Core 1) & Stack B (Core 2 + Core 3)
  // Explicit 2-element local arrays for broad Yosys / Verilator / Icarus compat
  genvar s;
  generate
    for (s = 0; s < 2; s++) begin : gen_stack
      logic [2:0]             s_req_cmd    [0:1];
      logic [LINE_ADDR_W-1:0] s_req_addr   [0:1];
      logic [LINE_BITS-1:0]   s_req_data   [0:1];
      logic [1:0]             s_fwd_cmd    [0:1];
      logic [LINE_ADDR_W-1:0] s_fwd_addr   [0:1];
      logic [1:0]             s_prsp_cmd   [0:1];
      logic [LINE_ADDR_W-1:0] s_prsp_addr  [0:1];
      logic [LINE_BITS-1:0]   s_prsp_data  [0:1];
      logic [2:0]             s_rsp_cmd    [0:1];
      logic [LINE_ADDR_W-1:0] s_rsp_addr   [0:1];
      logic [LINE_BITS-1:0]   s_rsp_data   [0:1];
      logic [31:0]            s_mmio_addr  [0:1];
      logic [31:0]            s_mmio_wdata [0:1];
      logic [3:0]             s_mmio_be    [0:1];
      logic [31:0]            s_mmio_rdata [0:1];
      logic [31:0]            s_rvfi_pc    [0:1];
      logic [31:0]            s_rvfi_insn  [0:1];
      logic [4:0]             s_rvfi_rd    [0:1];
      logic [31:0]            s_rvfi_wdata [0:1];
      logic [31:0]            s_rvfi_maddr [0:1];
      logic [31:0]            s_rvfi_mwdat [0:1];
      logic [3:0]             s_rvfi_mbe   [0:1];

      for (genvar k = 0; k < 2; k++) begin : gen_map
        assign c_req_cmd[s*2 + k]       = s_req_cmd[k];
        assign c_req_addr[s*2 + k]      = s_req_addr[k];
        assign c_req_data[s*2 + k]      = s_req_data[k];
        assign s_fwd_cmd[k]             = c_fwd_cmd[s*2 + k];
        assign s_fwd_addr[k]            = c_fwd_addr[s*2 + k];
        assign c_prsp_cmd[s*2 + k]      = s_prsp_cmd[k];
        assign c_prsp_addr[s*2 + k]     = s_prsp_addr[k];
        assign c_prsp_data[s*2 + k]     = s_prsp_data[k];
        assign s_rsp_cmd[k]             = c_rsp_cmd[s*2 + k];
        assign s_rsp_addr[k]            = c_rsp_addr[s*2 + k];
        assign s_rsp_data[k]            = c_rsp_data[s*2 + k];
        assign mmio_req_addr[s*2 + k]   = s_mmio_addr[k];
        assign mmio_req_wdata[s*2 + k]  = s_mmio_wdata[k];
        assign mmio_req_be[s*2 + k]     = s_mmio_be[k];
        assign s_mmio_rdata[k]          = mmio_rsp_rdata[s*2 + k];
        assign rvfi_pc[s*2 + k]         = s_rvfi_pc[k];
        assign rvfi_insn[s*2 + k]       = s_rvfi_insn[k];
        assign rvfi_rd_addr[s*2 + k]    = s_rvfi_rd[k];
        assign rvfi_rd_wdata[s*2 + k]   = s_rvfi_wdata[k];
        assign rvfi_mem_addr[s*2 + k]   = s_rvfi_maddr[k];
        assign rvfi_mem_wdata[s*2 + k]  = s_rvfi_mwdat[k];
        assign rvfi_mem_be[s*2 + k]     = s_rvfi_mbe[k];
      end

      core_stack_pair #(
        .BASE_HART_ID (s * 2),
        .L1I_BYTES    (L1I_BYTES),
        .L1D_BYTES    (L1D_BYTES),
        .TSV_LAT_BOT  (TSV_LAT_BOT),
        .TSV_LAT_TOP  (TSV_LAT_TOP)
      ) u_stack (
        .clk             (clk),
        .rst_n           (rst_n),
        .boot_addr       (boot_addr),
        .d2d_req_valid   (c_req_valid[s*2 +: 2]),
        .d2d_req_cmd     (s_req_cmd),
        .d2d_req_addr    (s_req_addr),
        .d2d_req_data    (s_req_data),
        .d2d_req_ready   (c_req_ready[s*2 +: 2]),
        .d2d_fwd_valid   (c_fwd_valid[s*2 +: 2]),
        .d2d_fwd_cmd     (s_fwd_cmd),
        .d2d_fwd_addr    (s_fwd_addr),
        .d2d_fwd_ready   (c_fwd_ready[s*2 +: 2]),
        .d2d_prsp_valid  (c_prsp_valid[s*2 +: 2]),
        .d2d_prsp_cmd    (s_prsp_cmd),
        .d2d_prsp_addr   (s_prsp_addr),
        .d2d_prsp_data   (s_prsp_data),
        .d2d_prsp_ready  (c_prsp_ready[s*2 +: 2]),
        .d2d_rsp_valid   (c_rsp_valid[s*2 +: 2]),
        .d2d_rsp_cmd     (s_rsp_cmd),
        .d2d_rsp_addr    (s_rsp_addr),
        .d2d_rsp_data    (s_rsp_data),
        .d2d_rsp_ready   (c_rsp_ready[s*2 +: 2]),
        .mmio_req_valid  (mmio_req_valid[s*2 +: 2]),
        .mmio_req_we     (mmio_req_we[s*2 +: 2]),
        .mmio_req_addr   (s_mmio_addr),
        .mmio_req_wdata  (s_mmio_wdata),
        .mmio_req_be     (s_mmio_be),
        .mmio_req_ready  (mmio_req_ready[s*2 +: 2]),
        .mmio_rsp_valid  (mmio_rsp_valid[s*2 +: 2]),
        .mmio_rsp_rdata  (s_mmio_rdata),
        .halted_o        (halted_o[s*2 +: 2]),
        .perf_l1d_hit_o  (perf_l1d_hit_o[s*2 +: 2]),
        .perf_l1d_miss_o (perf_l1d_miss_o[s*2 +: 2]),
        .perf_l1d_wb_o   (perf_l1d_wb_o[s*2 +: 2]),
        .rvfi_valid      (rvfi_valid[s*2 +: 2]),
        .rvfi_pc         (s_rvfi_pc),
        .rvfi_insn       (s_rvfi_insn),
        .rvfi_rd_we      (rvfi_rd_we[s*2 +: 2]),
        .rvfi_rd_addr    (s_rvfi_rd),
        .rvfi_rd_wdata   (s_rvfi_wdata),
        .rvfi_mem_we     (rvfi_mem_we[s*2 +: 2]),
        .rvfi_mem_re     (rvfi_mem_re[s*2 +: 2]),
        .rvfi_mem_addr   (s_rvfi_maddr),
        .rvfi_mem_wdata  (s_rvfi_mwdat),
        .rvfi_mem_be     (s_rvfi_mbe),
        .rvfi_trap       (rvfi_trap[s*2 +: 2])
      );
    end
  endgenerate

  // D2D / 3D TSV NoC Router
  d2d_noc_router u_noc_router (
    .clk           (clk),
    .rst_n         (rst_n),
    .c_req_valid   (c_req_valid),
    .c_req_cmd     (c_req_cmd),
    .c_req_addr    (c_req_addr),
    .c_req_data    (c_req_data),
    .c_req_ready   (c_req_ready),
    .c_fwd_valid   (c_fwd_valid),
    .c_fwd_cmd     (c_fwd_cmd),
    .c_fwd_addr    (c_fwd_addr),
    .c_fwd_ready   (c_fwd_ready),
    .c_prsp_valid  (c_prsp_valid),
    .c_prsp_cmd    (c_prsp_cmd),
    .c_prsp_addr   (c_prsp_addr),
    .c_prsp_data   (c_prsp_data),
    .c_prsp_ready  (c_prsp_ready),
    .c_rsp_valid   (c_rsp_valid),
    .c_rsp_cmd     (c_rsp_cmd),
    .c_rsp_addr    (c_rsp_addr),
    .c_rsp_data    (c_rsp_data),
    .c_rsp_ready   (c_rsp_ready),
    .l2_req_valid  (l2_req_valid),
    .l2_req_cmd    (l2_req_cmd),
    .l2_req_addr   (l2_req_addr),
    .l2_req_data   (l2_req_data),
    .l2_req_src    (l2_req_src),
    .l2_req_ready  (l2_req_ready),
    .l2_fwd_valid  (l2_fwd_valid),
    .l2_fwd_cmd    (l2_fwd_cmd),
    .l2_fwd_addr   (l2_fwd_addr),
    .l2_fwd_dst    (l2_fwd_dst),
    .l2_fwd_ready  (l2_fwd_ready),
    .l2_prsp_valid (l2_prsp_valid),
    .l2_prsp_cmd   (l2_prsp_cmd),
    .l2_prsp_addr  (l2_prsp_addr),
    .l2_prsp_data  (l2_prsp_data),
    .l2_prsp_src   (l2_prsp_src),
    .l2_prsp_ready (l2_prsp_ready),
    .l2_rsp_valid  (l2_rsp_valid),
    .l2_rsp_cmd    (l2_rsp_cmd),
    .l2_rsp_addr   (l2_rsp_addr),
    .l2_rsp_data   (l2_rsp_data),
    .l2_rsp_dst    (l2_rsp_dst),
    .l2_rsp_ready  (l2_rsp_ready)
  );

  // Shared Public Cache (128 KB 4-Way Inclusive MSI Directory L2)
  l2_shared_cache #(
    .CACHE_BYTES (L2_BYTES)
  ) u_l2_shared (
    .clk           (clk),
    .rst_n         (rst_n),
    .req_valid     (l2_req_valid),
    .req_cmd       (l2_req_cmd),
    .req_addr      (l2_req_addr),
    .req_data      (l2_req_data),
    .req_src       (l2_req_src),
    .req_ready     (l2_req_ready),
    .fwd_valid     (l2_fwd_valid),
    .fwd_cmd       (l2_fwd_cmd),
    .fwd_addr      (l2_fwd_addr),
    .fwd_dst       (l2_fwd_dst),
    .fwd_ready     (l2_fwd_ready),
    .prsp_valid    (l2_prsp_valid),
    .prsp_cmd      (l2_prsp_cmd),
    .prsp_addr     (l2_prsp_addr),
    .prsp_data     (l2_prsp_data),
    .prsp_src      (l2_prsp_src),
    .prsp_ready    (l2_prsp_ready),
    .rsp_valid     (l2_rsp_valid),
    .rsp_cmd       (l2_rsp_cmd),
    .rsp_addr      (l2_rsp_addr),
    .rsp_data      (l2_rsp_data),
    .rsp_dst       (l2_rsp_dst),
    .rsp_ready     (l2_rsp_ready),
    .mem_req_valid (mem_req_valid),
    .mem_req_we    (mem_req_we),
    .mem_req_addr  (mem_req_addr),
    .mem_req_wdata (mem_req_wdata),
    .mem_req_ready (mem_req_ready),
    .mem_rsp_valid (mem_rsp_valid),
    .mem_rsp_rdata (mem_rsp_rdata),
    .perf_hit_o    (perf_l2_hit_o),
    .perf_miss_o   (perf_l2_miss_o),
    .perf_evict_o  (perf_l2_evict_o)
  );

endmodule
