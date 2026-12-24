// ============================================================================
// File: tb_top.sv
// Project: rv32im_3d_quadcore
// Description: Verilator-friendly SystemVerilog top testbench wrapper.
//              Instantiates the 4-core 3D-stacked ASIC DUT and coherence_sva.
//              External DRAM and MMIO are driven by dv/verilator/sim_main.cpp.
// ============================================================================

module tb_top
  import soc_pkg::*;
#(
  parameter int L1I_BYTES   = 8192,
  parameter int L1D_BYTES   = 8192,
  parameter int L2_BYTES    = 131072,
  parameter int TSV_LAT_BOT = 1,
  parameter int TSV_LAT_TOP = 2
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic [31:0]            boot_addr,

  // External Main Memory Interface (driven by C++ DRAM model)
  output logic                   mem_req_valid,
  output logic                   mem_req_we,
  output logic [LINE_ADDR_W-1:0] mem_req_addr,
  output logic [LINE_BITS-1:0]   mem_req_wdata,
  input  logic                   mem_req_ready,
  input  logic                   mem_rsp_valid,
  input  logic [LINE_BITS-1:0]   mem_rsp_rdata,

  // MMIO Bypass Ports (driven by C++ mailbox/tohost model)
  output logic [3:0]             mmio_req_valid,
  output logic [3:0]             mmio_req_we,
  output logic [31:0]            mmio_req_addr0,
  output logic [31:0]            mmio_req_addr1,
  output logic [31:0]            mmio_req_addr2,
  output logic [31:0]            mmio_req_addr3,
  output logic [31:0]            mmio_req_wdata0,
  output logic [31:0]            mmio_req_wdata1,
  output logic [31:0]            mmio_req_wdata2,
  output logic [31:0]            mmio_req_wdata3,
  input  logic [3:0]             mmio_rsp_valid,
  input  logic [31:0]            mmio_rsp_rdata0,
  input  logic [31:0]            mmio_rsp_rdata1,
  input  logic [31:0]            mmio_rsp_rdata2,
  input  logic [31:0]            mmio_rsp_rdata3,

  // Status & Performance
  output logic [3:0]             halted_o,
  output logic [3:0]             perf_l1d_hit_o,
  output logic [3:0]             perf_l1d_miss_o,
  output logic [3:0]             perf_l1d_wb_o,
  output logic                   perf_l2_hit_o,
  output logic                   perf_l2_miss_o,
  output logic                   perf_l2_evict_o,
  output int                     sva_error_count,

  // Flat Core 0..3 Retire Trace (clean Verilator C++ access)
  output logic [3:0]             rvfi_valid,
  output logic [31:0]            rvfi_pc0,
  output logic [31:0]            rvfi_insn0,
  output logic [3:0]             rvfi_rd_we,
  output logic [4:0]             rvfi_rd_addr0,
  output logic [31:0]            rvfi_rd_wdata0,
  output logic [3:0]             rvfi_mem_we,
  output logic [3:0]             rvfi_mem_re,
  output logic [31:0]            rvfi_mem_addr0,
  output logic [31:0]            rvfi_mem_wdata0,
  output logic [3:0]             rvfi_mem_be0,
  output logic [3:0]             rvfi_trap
);

  logic [31:0] mmio_req_addr  [0:3];
  logic [31:0] mmio_req_wdata [0:3];
  logic [3:0]  mmio_req_be    [0:3];
  logic [31:0] mmio_rsp_rdata [0:3];

  logic [31:0] rvfi_pc        [0:3];
  logic [31:0] rvfi_insn      [0:3];
  logic [4:0]  rvfi_rd_addr   [0:3];
  logic [31:0] rvfi_rd_wdata  [0:3];
  logic [31:0] rvfi_mem_addr  [0:3];
  logic [31:0] rvfi_mem_wdata [0:3];
  logic [3:0]  rvfi_mem_be    [0:3];

  assign mmio_req_addr0   = mmio_req_addr[0];
  assign mmio_req_addr1   = mmio_req_addr[1];
  assign mmio_req_addr2   = mmio_req_addr[2];
  assign mmio_req_addr3   = mmio_req_addr[3];
  assign mmio_req_wdata0  = mmio_req_wdata[0];
  assign mmio_req_wdata1  = mmio_req_wdata[1];
  assign mmio_req_wdata2  = mmio_req_wdata[2];
  assign mmio_req_wdata3  = mmio_req_wdata[3];
  assign mmio_rsp_rdata[0] = mmio_rsp_rdata0;
  assign mmio_rsp_rdata[1] = mmio_rsp_rdata1;
  assign mmio_rsp_rdata[2] = mmio_rsp_rdata2;
  assign mmio_rsp_rdata[3] = mmio_rsp_rdata3;

  assign rvfi_pc0        = rvfi_pc[0];
  assign rvfi_insn0      = rvfi_insn[0];
  assign rvfi_rd_addr0   = rvfi_rd_addr[0];
  assign rvfi_rd_wdata0  = rvfi_rd_wdata[0];
  assign rvfi_mem_addr0  = rvfi_mem_addr[0];
  assign rvfi_mem_wdata0 = rvfi_mem_wdata[0];
  assign rvfi_mem_be0    = rvfi_mem_be[0];

  asic_3d_quadcore_top #(
    .L1I_BYTES   (L1I_BYTES),
    .L1D_BYTES   (L1D_BYTES),
    .L2_BYTES    (L2_BYTES),
    .TSV_LAT_BOT (TSV_LAT_BOT),
    .TSV_LAT_TOP (TSV_LAT_TOP)
  ) u_dut (
    .clk             (clk),
    .rst_n           (rst_n),
    .boot_addr       (boot_addr),
    .mem_req_valid   (mem_req_valid),
    .mem_req_we      (mem_req_we),
    .mem_req_addr    (mem_req_addr),
    .mem_req_wdata   (mem_req_wdata),
    .mem_req_ready   (mem_req_ready),
    .mem_rsp_valid   (mem_rsp_valid),
    .mem_rsp_rdata   (mem_rsp_rdata),
    .mmio_req_valid  (mmio_req_valid),
    .mmio_req_we     (mmio_req_we),
    .mmio_req_addr   (mmio_req_addr),
    .mmio_req_wdata  (mmio_req_wdata),
    .mmio_req_be     (mmio_req_be),
    .mmio_req_ready  (4'b1111),
    .mmio_rsp_valid  (mmio_rsp_valid),
    .mmio_rsp_rdata  (mmio_rsp_rdata),
    .halted_o        (halted_o),
    .perf_l1d_hit_o  (perf_l1d_hit_o),
    .perf_l1d_miss_o (perf_l1d_miss_o),
    .perf_l1d_wb_o   (perf_l1d_wb_o),
    .perf_l2_hit_o   (perf_l2_hit_o),
    .perf_l2_miss_o  (perf_l2_miss_o),
    .perf_l2_evict_o (perf_l2_evict_o),
    .rvfi_valid      (rvfi_valid),
    .rvfi_pc         (rvfi_pc),
    .rvfi_insn       (rvfi_insn),
    .rvfi_rd_we      (rvfi_rd_we),
    .rvfi_rd_addr    (rvfi_rd_addr),
    .rvfi_rd_wdata   (rvfi_rd_wdata),
    .rvfi_mem_we     (rvfi_mem_we),
    .rvfi_mem_re     (rvfi_mem_re),
    .rvfi_mem_addr   (rvfi_mem_addr),
    .rvfi_mem_wdata  (rvfi_mem_wdata),
    .rvfi_mem_be     (rvfi_mem_be),
    .rvfi_trap       (rvfi_trap)
  );

  // Coherence & Protocol Assertion Monitor
  coherence_sva u_sva (
    .clk           (clk),
    .rst_n         (rst_n),
    .l2_req_valid  (u_dut.l2_req_valid),
    .l2_req_ready  (u_dut.l2_req_ready),
    .l2_req_cmd    (u_dut.l2_req_cmd),
    .l2_req_addr   (u_dut.l2_req_addr),
    .l2_req_src    (u_dut.l2_req_src),
    .l2_fwd_valid  (u_dut.l2_fwd_valid),
    .l2_fwd_ready  (u_dut.l2_fwd_ready),
    .l2_fwd_cmd    (u_dut.l2_fwd_cmd),
    .l2_fwd_addr   (u_dut.l2_fwd_addr),
    .l2_fwd_dst    (u_dut.l2_fwd_dst),
    .l2_prsp_valid (u_dut.l2_prsp_valid),
    .l2_prsp_ready (u_dut.l2_prsp_ready),
    .l2_prsp_cmd   (u_dut.l2_prsp_cmd),
    .l2_prsp_addr  (u_dut.l2_prsp_addr),
    .l2_rsp_valid  (u_dut.l2_rsp_valid),
    .l2_rsp_ready  (u_dut.l2_rsp_ready),
    .l2_rsp_cmd    (u_dut.l2_rsp_cmd),
    .l2_rsp_addr   (u_dut.l2_rsp_addr),
    .l2_rsp_dst    (u_dut.l2_rsp_dst),
    .mem_req_valid (mem_req_valid),
    .mem_req_ready (mem_req_ready),
    .mem_req_we    (mem_req_we),
    .mem_req_addr  (mem_req_addr),
    .rvfi_valid    (rvfi_valid),
    .rvfi_rd_we    (rvfi_rd_we),
    .rvfi_rd_addr  (rvfi_rd_addr),
    .rvfi_rd_wdata (rvfi_rd_wdata),
    .halted_o      (halted_o)
  );

  assign sva_error_count = u_sva.error_count;

endmodule
