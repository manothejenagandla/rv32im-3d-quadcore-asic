// ============================================================================
// File: core_stack_pair.sv
// Project: rv32im_3d_quadcore
// Description: Models a 3D-stacked pair of core chiplets (e.g. Stack A = 0/1,
//              Stack B = 2/3) with private middle SRAM per chiplet and
//              registered vertical TSV/D2D bridges to the base L2 die.
// ============================================================================

module core_stack_pair
  import soc_pkg::*;
#(
  parameter logic [31:0] BASE_HART_ID    = 32'd0,
  parameter int          L1I_BYTES       = 8192,
  parameter int          L1D_BYTES       = 8192,
  parameter int          TSV_LAT_BOT     = 1, // Bottom chiplet vertical TSV hops
  parameter int          TSV_LAT_TOP     = 2  // Top chiplet passes through bottom die
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic [31:0]            boot_addr,

  // 2 x 4-Channel D2D TSV Ports to Base L2 NoC Router
  output logic [1:0]             d2d_req_valid,
  output logic [2:0]             d2d_req_cmd  [0:1],
  output logic [LINE_ADDR_W-1:0] d2d_req_addr [0:1],
  output logic [LINE_BITS-1:0]   d2d_req_data [0:1],
  input  logic [1:0]             d2d_req_ready,

  input  logic [1:0]             d2d_fwd_valid,
  input  logic [1:0]             d2d_fwd_cmd  [0:1],
  input  logic [LINE_ADDR_W-1:0] d2d_fwd_addr [0:1],
  output logic [1:0]             d2d_fwd_ready,

  output logic [1:0]             d2d_prsp_valid,
  output logic [1:0]             d2d_prsp_cmd  [0:1],
  output logic [LINE_ADDR_W-1:0] d2d_prsp_addr [0:1],
  output logic [LINE_BITS-1:0]   d2d_prsp_data [0:1],
  input  logic [1:0]             d2d_prsp_ready,

  input  logic [1:0]             d2d_rsp_valid,
  input  logic [2:0]             d2d_rsp_cmd  [0:1],
  input  logic [LINE_ADDR_W-1:0] d2d_rsp_addr [0:1],
  input  logic [LINE_BITS-1:0]   d2d_rsp_data [0:1],
  output logic [1:0]             d2d_rsp_ready,

  // MMIO Bypass Ports
  output logic [1:0]             mmio_req_valid,
  output logic [1:0]             mmio_req_we,
  output logic [31:0]            mmio_req_addr  [0:1],
  output logic [31:0]            mmio_req_wdata [0:1],
  output logic [3:0]             mmio_req_be    [0:1],
  input  logic [1:0]             mmio_req_ready,
  input  logic [1:0]             mmio_rsp_valid,
  input  logic [31:0]            mmio_rsp_rdata [0:1],

  // Status & Performance
  output logic [1:0]             halted_o,
  output logic [1:0]             perf_l1d_hit_o,
  output logic [1:0]             perf_l1d_miss_o,
  output logic [1:0]             perf_l1d_wb_o,

  // Retire Trace (DV)
  output logic [1:0]             rvfi_valid,
  output logic [31:0]            rvfi_pc        [0:1],
  output logic [31:0]            rvfi_insn      [0:1],
  output logic [1:0]             rvfi_rd_we,
  output logic [4:0]             rvfi_rd_addr   [0:1],
  output logic [31:0]            rvfi_rd_wdata  [0:1],
  output logic [1:0]             rvfi_mem_we,
  output logic [1:0]             rvfi_mem_re,
  output logic [31:0]            rvfi_mem_addr  [0:1],
  output logic [31:0]            rvfi_mem_wdata [0:1],
  output logic [3:0]             rvfi_mem_be    [0:1],
  output logic [1:0]             rvfi_trap
);

  localparam int REQ_W  = 3 + LINE_ADDR_W + LINE_BITS;
  localparam int FWD_W  = 2 + LINE_ADDR_W;
  localparam int PRSP_W = 2 + LINE_ADDR_W + LINE_BITS;
  localparam int RSP_W  = 3 + LINE_ADDR_W + LINE_BITS;

  genvar i;
  generate
    for (i = 0; i < 2; i++) begin : gen_die
      localparam int TSV_LAT = (i == 0) ? TSV_LAT_BOT : TSV_LAT_TOP;

      logic                   c_req_valid, c_req_ready;
      logic [2:0]             c_req_cmd;
      logic [LINE_ADDR_W-1:0] c_req_addr;
      logic [LINE_BITS-1:0]   c_req_data;

      logic                   c_fwd_valid, c_fwd_ready;
      logic [1:0]             c_fwd_cmd;
      logic [LINE_ADDR_W-1:0] c_fwd_addr;

      logic                   c_prsp_valid, c_prsp_ready;
      logic [1:0]             c_prsp_cmd;
      logic [LINE_ADDR_W-1:0] c_prsp_addr;
      logic [LINE_BITS-1:0]   c_prsp_data;

      logic                   c_rsp_valid, c_rsp_ready;
      logic [2:0]             c_rsp_cmd;
      logic [LINE_ADDR_W-1:0] c_rsp_addr;
      logic [LINE_BITS-1:0]   c_rsp_data;

      core_chiplet #(
        .HART_ID   (BASE_HART_ID + i),
        .L1I_BYTES (L1I_BYTES),
        .L1D_BYTES (L1D_BYTES)
      ) u_chiplet (
        .clk             (clk),
        .rst_n           (rst_n),
        .boot_addr       (boot_addr),
        .d2d_req_valid   (c_req_valid),
        .d2d_req_cmd     (c_req_cmd),
        .d2d_req_addr    (c_req_addr),
        .d2d_req_data    (c_req_data),
        .d2d_req_ready   (c_req_ready),
        .d2d_fwd_valid   (c_fwd_valid),
        .d2d_fwd_cmd     (c_fwd_cmd),
        .d2d_fwd_addr    (c_fwd_addr),
        .d2d_fwd_ready   (c_fwd_ready),
        .d2d_prsp_valid  (c_prsp_valid),
        .d2d_prsp_cmd    (c_prsp_cmd),
        .d2d_prsp_addr   (c_prsp_addr),
        .d2d_prsp_data   (c_prsp_data),
        .d2d_prsp_ready  (c_prsp_ready),
        .d2d_rsp_valid   (c_rsp_valid),
        .d2d_rsp_cmd     (c_rsp_cmd),
        .d2d_rsp_addr    (c_rsp_addr),
        .d2d_rsp_data    (c_rsp_data),
        .d2d_rsp_ready   (c_rsp_ready),
        .mmio_req_valid  (mmio_req_valid[i]),
        .mmio_req_we     (mmio_req_we[i]),
        .mmio_req_addr   (mmio_req_addr[i]),
        .mmio_req_wdata  (mmio_req_wdata[i]),
        .mmio_req_be     (mmio_req_be[i]),
        .mmio_req_ready  (mmio_req_ready[i]),
        .mmio_rsp_valid  (mmio_rsp_valid[i]),
        .mmio_rsp_rdata  (mmio_rsp_rdata[i]),
        .halted_o        (halted_o[i]),
        .perf_l1d_hit_o  (perf_l1d_hit_o[i]),
        .perf_l1d_miss_o (perf_l1d_miss_o[i]),
        .perf_l1d_wb_o   (perf_l1d_wb_o[i]),
        .rvfi_valid      (rvfi_valid[i]),
        .rvfi_pc         (rvfi_pc[i]),
        .rvfi_insn       (rvfi_insn[i]),
        .rvfi_rd_we      (rvfi_rd_we[i]),
        .rvfi_rd_addr    (rvfi_rd_addr[i]),
        .rvfi_rd_wdata   (rvfi_rd_wdata[i]),
        .rvfi_mem_we     (rvfi_mem_we[i]),
        .rvfi_mem_re     (rvfi_mem_re[i]),
        .rvfi_mem_addr   (rvfi_mem_addr[i]),
        .rvfi_mem_wdata  (rvfi_mem_wdata[i]),
        .rvfi_mem_be     (rvfi_mem_be[i]),
        .rvfi_trap       (rvfi_trap[i])
      );

      // Vertical TSV elastic bridges (bottom die: 1 hop, top die: 2 hops)
      d2d_tsv_link #(.DATA_W(REQ_W), .LATENCY_STAGES(TSV_LAT)) u_tsv_req (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (c_req_valid),
        .s_ready (c_req_ready),
        .s_data  ({c_req_cmd, c_req_addr, c_req_data}),
        .m_valid (d2d_req_valid[i]),
        .m_ready (d2d_req_ready[i]),
        .m_data  ({d2d_req_cmd[i], d2d_req_addr[i], d2d_req_data[i]})
      );

      d2d_tsv_link #(.DATA_W(FWD_W), .LATENCY_STAGES(TSV_LAT)) u_tsv_fwd (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (d2d_fwd_valid[i]),
        .s_ready (d2d_fwd_ready[i]),
        .s_data  ({d2d_fwd_cmd[i], d2d_fwd_addr[i]}),
        .m_valid (c_fwd_valid),
        .m_ready (c_fwd_ready),
        .m_data  ({c_fwd_cmd, c_fwd_addr})
      );

      d2d_tsv_link #(.DATA_W(PRSP_W), .LATENCY_STAGES(TSV_LAT)) u_tsv_prsp (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (c_prsp_valid),
        .s_ready (c_prsp_ready),
        .s_data  ({c_prsp_cmd, c_prsp_addr, c_prsp_data}),
        .m_valid (d2d_prsp_valid[i]),
        .m_ready (d2d_prsp_ready[i]),
        .m_data  ({d2d_prsp_cmd[i], d2d_prsp_addr[i], d2d_prsp_data[i]})
      );

      d2d_tsv_link #(.DATA_W(RSP_W), .LATENCY_STAGES(TSV_LAT)) u_tsv_rsp (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_valid (d2d_rsp_valid[i]),
        .s_ready (d2d_rsp_ready[i]),
        .s_data  ({d2d_rsp_cmd[i], d2d_rsp_addr[i], d2d_rsp_data[i]}),
        .m_valid (c_rsp_valid),
        .m_ready (c_rsp_ready),
        .m_data  ({c_rsp_cmd, c_rsp_addr, c_rsp_data})
      );
    end
  endgenerate

endmodule
