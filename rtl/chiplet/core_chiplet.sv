// ============================================================================
// File: core_chiplet.sv
// Project: rv32im_3d_quadcore
// Description: Single self-contained Core Chiplet partition:
//                - 32-bit 6-stage RV32IM core
//                - Middle private SRAM tier: 8 KB L1I + 8 KB L1D (= 16 KB/core)
//                - Uncacheable MMIO bypass (0xF000_0000 - 0xFFFF_FFFF)
//                - Local L1D/L1I D2D REQ/RSP arbiter onto 4-channel TSV interface
// ============================================================================

module core_chiplet
  import soc_pkg::*;
#(
  parameter logic [31:0] HART_ID   = 32'd0,
  parameter int          L1I_BYTES = 8192,
  parameter int          L1D_BYTES = 8192
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic [31:0]            boot_addr,

  // 4-Channel D2D / 3D TSV Interface
  output logic                   d2d_req_valid,
  output logic [2:0]             d2d_req_cmd,
  output logic [LINE_ADDR_W-1:0] d2d_req_addr,
  output logic [LINE_BITS-1:0]   d2d_req_data,
  input  logic                   d2d_req_ready,

  input  logic                   d2d_fwd_valid,
  input  logic [1:0]             d2d_fwd_cmd,
  input  logic [LINE_ADDR_W-1:0] d2d_fwd_addr,
  output logic                   d2d_fwd_ready,

  output logic                   d2d_prsp_valid,
  output logic [1:0]             d2d_prsp_cmd,
  output logic [LINE_ADDR_W-1:0] d2d_prsp_addr,
  output logic [LINE_BITS-1:0]   d2d_prsp_data,
  input  logic                   d2d_prsp_ready,

  input  logic                   d2d_rsp_valid,
  input  logic [2:0]             d2d_rsp_cmd,
  input  logic [LINE_ADDR_W-1:0] d2d_rsp_addr,
  input  logic [LINE_BITS-1:0]   d2d_rsp_data,
  output logic                   d2d_rsp_ready,

  // Uncacheable MMIO Bypass Interface
  output logic                   mmio_req_valid,
  output logic                   mmio_req_we,
  output logic [31:0]            mmio_req_addr,
  output logic [31:0]            mmio_req_wdata,
  output logic [3:0]             mmio_req_be,
  input  logic                   mmio_req_ready,
  input  logic                   mmio_rsp_valid,
  input  logic [31:0]            mmio_rsp_rdata,

  // Status & Performance
  output logic                   halted_o,
  output logic                   perf_l1d_hit_o,
  output logic                   perf_l1d_miss_o,
  output logic                   perf_l1d_wb_o,

  // Commit / Retire Trace (for DV)
  output logic                   rvfi_valid,
  output logic [31:0]            rvfi_pc,
  output logic [31:0]            rvfi_insn,
  output logic                   rvfi_rd_we,
  output logic [4:0]             rvfi_rd_addr,
  output logic [31:0]            rvfi_rd_wdata,
  output logic                   rvfi_mem_we,
  output logic                   rvfi_mem_re,
  output logic [31:0]            rvfi_mem_addr,
  output logic [31:0]            rvfi_mem_wdata,
  output logic [3:0]             rvfi_mem_be,
  output logic                   rvfi_trap
);

  // Core <-> L1I wires
  logic        ic_req_valid, ic_req_ready;
  logic [31:0] ic_req_addr;
  logic        ic_rsp_valid, ic_rsp_ready;
  logic [31:0] ic_rsp_data;
  logic        ic_inv_req, ic_inv_done;

  // Core <-> Data / MMIO wires
  logic        dc_req_valid, dc_req_we, dc_req_ready;
  logic [31:0] dc_req_addr, dc_req_wdata;
  logic [3:0]  dc_req_be;
  logic        dc_rsp_valid;
  logic [31:0] dc_rsp_rdata;

  // MMIO demux
  logic        is_mmio;
  logic        l1d_cpu_req_valid, l1d_cpu_req_ready;
  logic        l1d_cpu_rsp_valid;
  logic [31:0] l1d_cpu_rsp_rdata;

  assign is_mmio           = is_mmio_addr(dc_req_addr);
  assign mmio_req_valid    = dc_req_valid && is_mmio;
  assign mmio_req_we       = dc_req_we;
  assign mmio_req_addr     = dc_req_addr;
  assign mmio_req_wdata    = dc_req_wdata;
  assign mmio_req_be       = dc_req_be;

  assign l1d_cpu_req_valid = dc_req_valid && !is_mmio;
  assign dc_req_ready      = is_mmio ? mmio_req_ready : l1d_cpu_req_ready;
  assign dc_rsp_valid      = mmio_rsp_valid || l1d_cpu_rsp_valid;
  assign dc_rsp_rdata      = mmio_rsp_valid ? mmio_rsp_rdata : l1d_cpu_rsp_rdata;

  // RV32IM 6-stage Core
  rv32im_core #(
    .HART_ID (HART_ID)
  ) u_core (
    .clk            (clk),
    .rst_n          (rst_n),
    .boot_addr      (boot_addr),
    .ic_req_valid   (ic_req_valid),
    .ic_req_addr    (ic_req_addr),
    .ic_req_ready   (ic_req_ready),
    .ic_rsp_valid   (ic_rsp_valid),
    .ic_rsp_data    (ic_rsp_data),
    .ic_rsp_ready   (ic_rsp_ready),
    .ic_inv_req     (ic_inv_req),
    .ic_inv_done    (ic_inv_done),
    .dc_req_valid   (dc_req_valid),
    .dc_req_we      (dc_req_we),
    .dc_req_addr    (dc_req_addr),
    .dc_req_wdata   (dc_req_wdata),
    .dc_req_be      (dc_req_be),
    .dc_req_ready   (dc_req_ready),
    .dc_rsp_valid   (dc_rsp_valid),
    .dc_rsp_rdata   (dc_rsp_rdata),
    .halted_o       (halted_o),
    .rvfi_valid     (rvfi_valid),
    .rvfi_pc        (rvfi_pc),
    .rvfi_insn      (rvfi_insn),
    .rvfi_rd_we     (rvfi_rd_we),
    .rvfi_rd_addr   (rvfi_rd_addr),
    .rvfi_rd_wdata  (rvfi_rd_wdata),
    .rvfi_mem_we    (rvfi_mem_we),
    .rvfi_mem_re    (rvfi_mem_re),
    .rvfi_mem_addr  (rvfi_mem_addr),
    .rvfi_mem_wdata (rvfi_mem_wdata),
    .rvfi_mem_be    (rvfi_mem_be),
    .rvfi_trap      (rvfi_trap)
  );

  // Private L1I <-> Arbiter wires
  logic                   ic_d2d_req_valid, ic_d2d_req_ready;
  logic [LINE_ADDR_W-1:0] ic_d2d_req_addr;
  logic                   ic_d2d_rsp_valid, ic_d2d_rsp_ready;

  // Private L1D <-> Arbiter wires
  logic                   ld_d2d_req_valid, ld_d2d_req_ready;
  logic [2:0]             ld_d2d_req_cmd;
  logic [LINE_ADDR_W-1:0] ld_d2d_req_addr;
  logic [LINE_BITS-1:0]   ld_d2d_req_data;
  logic                   ld_d2d_rsp_valid, ld_d2d_rsp_ready;

  // Private SRAM Tier: 8 KB L1I
  l1i_cache #(
    .CACHE_BYTES (L1I_BYTES)
  ) u_l1i (
    .clk           (clk),
    .rst_n         (rst_n),
    .ic_req_valid  (ic_req_valid),
    .ic_req_addr   (ic_req_addr),
    .ic_req_ready  (ic_req_ready),
    .ic_rsp_valid  (ic_rsp_valid),
    .ic_rsp_data   (ic_rsp_data),
    .ic_rsp_ready  (ic_rsp_ready),
    .ic_inv_req    (ic_inv_req),
    .ic_inv_done   (ic_inv_done),
    .d2d_req_valid (ic_d2d_req_valid),
    .d2d_req_addr  (ic_d2d_req_addr),
    .d2d_req_ready (ic_d2d_req_ready),
    .d2d_rsp_valid (ic_d2d_rsp_valid),
    .d2d_rsp_data  (d2d_rsp_data),
    .d2d_rsp_ready (ic_d2d_rsp_ready)
  );

  // Private SRAM Tier: 8 KB 2-way MSI Coherent L1D
  l1d_cache #(
    .CACHE_BYTES (L1D_BYTES)
  ) u_l1d (
    .clk            (clk),
    .rst_n          (rst_n),
    .cpu_req_valid  (l1d_cpu_req_valid),
    .cpu_req_we     (dc_req_we),
    .cpu_req_addr   (dc_req_addr),
    .cpu_req_wdata  (dc_req_wdata),
    .cpu_req_be     (dc_req_be),
    .cpu_req_ready  (l1d_cpu_req_ready),
    .cpu_rsp_valid  (l1d_cpu_rsp_valid),
    .cpu_rsp_rdata  (l1d_cpu_rsp_rdata),
    .d2d_req_valid  (ld_d2d_req_valid),
    .d2d_req_cmd    (ld_d2d_req_cmd),
    .d2d_req_addr   (ld_d2d_req_addr),
    .d2d_req_data   (ld_d2d_req_data),
    .d2d_req_ready  (ld_d2d_req_ready),
    .d2d_fwd_valid  (d2d_fwd_valid),
    .d2d_fwd_cmd    (d2d_fwd_cmd),
    .d2d_fwd_addr   (d2d_fwd_addr),
    .d2d_fwd_ready  (d2d_fwd_ready),
    .d2d_prsp_valid (d2d_prsp_valid),
    .d2d_prsp_cmd   (d2d_prsp_cmd),
    .d2d_prsp_addr  (d2d_prsp_addr),
    .d2d_prsp_data  (d2d_prsp_data),
    .d2d_prsp_ready (d2d_prsp_ready),
    .d2d_rsp_valid  (ld_d2d_rsp_valid),
    .d2d_rsp_cmd    (d2d_rsp_cmd),
    .d2d_rsp_addr   (d2d_rsp_addr),
    .d2d_rsp_data   (d2d_rsp_data),
    .d2d_rsp_ready  (ld_d2d_rsp_ready),
    .perf_hit_o     (perf_l1d_hit_o),
    .perf_miss_o    (perf_l1d_miss_o),
    .perf_wb_o      (perf_l1d_wb_o)
  );

  // Sticky REQ Arbiter (L1D priority over L1I, locked until handshake)
  logic req_lock_q;
  logic req_grant_ld_q;
  logic grant_ld;

  assign grant_ld = req_lock_q ? req_grant_ld_q : ld_d2d_req_valid;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      req_lock_q     <= 1'b0;
      req_grant_ld_q <= 1'b0;
    end else begin
      if (d2d_req_valid && d2d_req_ready) begin
        req_lock_q <= 1'b0;
      end else if (d2d_req_valid && !req_lock_q) begin
        req_lock_q     <= 1'b1;
        req_grant_ld_q <= grant_ld;
      end
    end
  end

  always_comb begin
    if (grant_ld) begin
      d2d_req_valid    = ld_d2d_req_valid;
      d2d_req_cmd      = ld_d2d_req_cmd;
      d2d_req_addr     = ld_d2d_req_addr;
      d2d_req_data     = ld_d2d_req_data;
      ld_d2d_req_ready = d2d_req_ready;
      ic_d2d_req_ready = 1'b0;
    end else begin
      d2d_req_valid    = ic_d2d_req_valid;
      d2d_req_cmd      = REQ_IC_FETCH;
      d2d_req_addr     = ic_d2d_req_addr;
      d2d_req_data     = '0;
      ld_d2d_req_ready = 1'b0;
      ic_d2d_req_ready = d2d_req_ready;
    end
  end

  // RSP demux by command type
  logic rsp_is_ic;
  assign rsp_is_ic        = (d2d_rsp_cmd == RSP_IC_DATA);
  assign ic_d2d_rsp_valid = d2d_rsp_valid && rsp_is_ic;
  assign ld_d2d_rsp_valid = d2d_rsp_valid && !rsp_is_ic;
  assign d2d_rsp_ready    = rsp_is_ic ? ic_d2d_rsp_ready : ld_d2d_rsp_ready;

endmodule
