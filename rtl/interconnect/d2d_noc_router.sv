// ============================================================================
// File: d2d_noc_router.sv
// Project: rv32im_3d_quadcore
// Description: 4-chiplet to L2 cross-stack D2D / TSV NoC router.
//              - Round-robin locked arbitration on REQ and PRSP (fair, no starvation)
//              - Destination-routed demux on FWD and RSP
// ============================================================================

module d2d_noc_router
  import soc_pkg::*;
(
  input  logic                   clk,
  input  logic                   rst_n,

  // 4 Core Chiplet Side Ports
  input  logic [3:0]             c_req_valid,
  input  logic [2:0]             c_req_cmd   [0:3],
  input  logic [LINE_ADDR_W-1:0] c_req_addr  [0:3],
  input  logic [LINE_BITS-1:0]   c_req_data  [0:3],
  output logic [3:0]             c_req_ready,

  output logic [3:0]             c_fwd_valid,
  output logic [1:0]             c_fwd_cmd   [0:3],
  output logic [LINE_ADDR_W-1:0] c_fwd_addr  [0:3],
  input  logic [3:0]             c_fwd_ready,

  input  logic [3:0]             c_prsp_valid,
  input  logic [1:0]             c_prsp_cmd  [0:3],
  input  logic [LINE_ADDR_W-1:0] c_prsp_addr [0:3],
  input  logic [LINE_BITS-1:0]   c_prsp_data [0:3],
  output logic [3:0]             c_prsp_ready,

  output logic [3:0]             c_rsp_valid,
  output logic [2:0]             c_rsp_cmd   [0:3],
  output logic [LINE_ADDR_W-1:0] c_rsp_addr  [0:3],
  output logic [LINE_BITS-1:0]   c_rsp_data  [0:3],
  input  logic [3:0]             c_rsp_ready,

  // Shared L2 Side Ports
  output logic                   l2_req_valid,
  output logic [2:0]             l2_req_cmd,
  output logic [LINE_ADDR_W-1:0] l2_req_addr,
  output logic [LINE_BITS-1:0]   l2_req_data,
  output logic [CORE_ID_W-1:0]   l2_req_src,
  input  logic                   l2_req_ready,

  input  logic                   l2_fwd_valid,
  input  logic [1:0]             l2_fwd_cmd,
  input  logic [LINE_ADDR_W-1:0] l2_fwd_addr,
  input  logic [CORE_ID_W-1:0]   l2_fwd_dst,
  output logic                   l2_fwd_ready,

  output logic                   l2_prsp_valid,
  output logic [1:0]             l2_prsp_cmd,
  output logic [LINE_ADDR_W-1:0] l2_prsp_addr,
  output logic [LINE_BITS-1:0]   l2_prsp_data,
  output logic [CORE_ID_W-1:0]   l2_prsp_src,
  input  logic                   l2_prsp_ready,

  input  logic                   l2_rsp_valid,
  input  logic [2:0]             l2_rsp_cmd,
  input  logic [LINE_ADDR_W-1:0] l2_rsp_addr,
  input  logic [LINE_BITS-1:0]   l2_rsp_data,
  input  logic [CORE_ID_W-1:0]   l2_rsp_dst,
  output logic                   l2_rsp_ready
);

  // Round-robin helper starting from ptr
  function automatic logic [1:0] rr_pick(input logic [3:0] vld, input logic [1:0] ptr);
    logic [1:0] idx;
    for (int k = 0; k < 4; k++) begin
      idx = ptr + k[1:0];
      if (vld[idx]) return idx;
    end
    return ptr;
  endfunction

  // ---- REQ Round-Robin Locked Arbiter ----
  logic [1:0] req_rr_ptr_q;
  logic       req_lock_q;
  logic [1:0] req_grant_q;
  logic [1:0] req_sel;

  assign req_sel = req_lock_q ? req_grant_q : rr_pick(c_req_valid, req_rr_ptr_q);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      req_rr_ptr_q <= 2'd0;
      req_lock_q   <= 1'b0;
      req_grant_q  <= 2'd0;
    end else begin
      if (l2_req_valid && l2_req_ready) begin
        req_lock_q   <= 1'b0;
        req_rr_ptr_q <= req_sel + 2'd1;
      end else if (l2_req_valid && !req_lock_q) begin
        req_lock_q  <= 1'b1;
        req_grant_q <= req_sel;
      end
    end
  end

  always_comb begin
    l2_req_valid = c_req_valid[req_sel];
    l2_req_cmd   = c_req_cmd[req_sel];
    l2_req_addr  = c_req_addr[req_sel];
    l2_req_data  = c_req_data[req_sel];
    l2_req_src   = req_sel;
    c_req_ready  = 4'b0000;
    c_req_ready[req_sel] = l2_req_ready;
  end

  // ---- PRSP Round-Robin Locked Arbiter ----
  logic [1:0] prsp_rr_ptr_q;
  logic       prsp_lock_q;
  logic [1:0] prsp_grant_q;
  logic [1:0] prsp_sel;

  assign prsp_sel = prsp_lock_q ? prsp_grant_q : rr_pick(c_prsp_valid, prsp_rr_ptr_q);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      prsp_rr_ptr_q <= 2'd0;
      prsp_lock_q   <= 1'b0;
      prsp_grant_q  <= 2'd0;
    end else begin
      if (l2_prsp_valid && l2_prsp_ready) begin
        prsp_lock_q   <= 1'b0;
        prsp_rr_ptr_q <= prsp_sel + 2'd1;
      end else if (l2_prsp_valid && !prsp_lock_q) begin
        prsp_lock_q  <= 1'b1;
        prsp_grant_q <= prsp_sel;
      end
    end
  end

  always_comb begin
    l2_prsp_valid = c_prsp_valid[prsp_sel];
    l2_prsp_cmd   = c_prsp_cmd[prsp_sel];
    l2_prsp_addr  = c_prsp_addr[prsp_sel];
    l2_prsp_data  = c_prsp_data[prsp_sel];
    l2_prsp_src   = prsp_sel;
    c_prsp_ready  = 4'b0000;
    c_prsp_ready[prsp_sel] = l2_prsp_ready;
  end

  // ---- FWD Destination Demux ----
  always_comb begin
    c_fwd_valid = 4'b0000;
    for (int i = 0; i < 4; i++) begin
      c_fwd_cmd[i]  = l2_fwd_cmd;
      c_fwd_addr[i] = l2_fwd_addr;
    end
    c_fwd_valid[l2_fwd_dst] = l2_fwd_valid;
    l2_fwd_ready            = c_fwd_ready[l2_fwd_dst];
  end

  // ---- RSP Destination Demux ----
  always_comb begin
    c_rsp_valid = 4'b0000;
    for (int i = 0; i < 4; i++) begin
      c_rsp_cmd[i]  = l2_rsp_cmd;
      c_rsp_addr[i] = l2_rsp_addr;
      c_rsp_data[i] = l2_rsp_data;
    end
    c_rsp_valid[l2_rsp_dst] = l2_rsp_valid;
    l2_rsp_ready            = c_rsp_ready[l2_rsp_dst];
  end

endmodule
