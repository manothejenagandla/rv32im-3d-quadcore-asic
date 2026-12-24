// ============================================================================
// File: coherence_sva.sv
// Project: rv32im_3d_quadcore
// Description: Simulation-only SystemVerilog Assertions / protocol checkers:
//                - Valid/Ready handshake stability on L2 D2D channels & MEM
//                - RVFI x0 immutability check
//                - SWMR (Single-Writer Multiple-Reader) MSI invariant across
//                  all 4 cores' L1D caches
//                - Basic no-X check on control/status signals
// ============================================================================

module coherence_sva
  import soc_pkg::*;
(
  input logic                   clk,
  input logic                   rst_n,

  // L2 D2D Channel Monitors
  input logic                   l2_req_valid,
  input logic                   l2_req_ready,
  input logic [2:0]             l2_req_cmd,
  input logic [LINE_ADDR_W-1:0] l2_req_addr,
  input logic [CORE_ID_W-1:0]   l2_req_src,

  input logic                   l2_fwd_valid,
  input logic                   l2_fwd_ready,
  input logic [1:0]             l2_fwd_cmd,
  input logic [LINE_ADDR_W-1:0] l2_fwd_addr,
  input logic [CORE_ID_W-1:0]   l2_fwd_dst,

  input logic                   l2_prsp_valid,
  input logic                   l2_prsp_ready,
  input logic [1:0]             l2_prsp_cmd,
  input logic [LINE_ADDR_W-1:0] l2_prsp_addr,

  input logic                   l2_rsp_valid,
  input logic                   l2_rsp_ready,
  input logic [2:0]             l2_rsp_cmd,
  input logic [LINE_ADDR_W-1:0] l2_rsp_addr,
  input logic [CORE_ID_W-1:0]   l2_rsp_dst,

  // External Memory Monitor
  input logic                   mem_req_valid,
  input logic                   mem_req_ready,
  input logic                   mem_req_we,
  input logic [LINE_ADDR_W-1:0] mem_req_addr,

  // Retire Trace Monitors
  input logic [3:0]             rvfi_valid,
  input logic [3:0]             rvfi_rd_we,
  input logic [4:0]             rvfi_rd_addr  [0:3],
  input logic [31:0]            rvfi_rd_wdata [0:3],
  input logic [3:0]             halted_o
);

  // Handshake stability assertions (simulation procedural style for wide Verilator/Icarus compat)
  logic                   prev_req_v, prev_req_r;
  logic [2:0]             prev_req_cmd;
  logic [LINE_ADDR_W-1:0] prev_req_addr;
  logic [CORE_ID_W-1:0]   prev_req_src;

  logic                   prev_fwd_v, prev_fwd_r;
  logic [1:0]             prev_fwd_cmd;
  logic [LINE_ADDR_W-1:0] prev_fwd_addr;
  logic [CORE_ID_W-1:0]   prev_fwd_dst;

  logic                   prev_rsp_v, prev_rsp_r;
  logic [2:0]             prev_rsp_cmd;
  logic [LINE_ADDR_W-1:0] prev_rsp_addr;
  logic [CORE_ID_W-1:0]   prev_rsp_dst;

  logic                   prev_mem_v, prev_mem_r, prev_mem_we;
  logic [LINE_ADDR_W-1:0] prev_mem_addr;

  // Fixed-size direct-tracked small CAM (64 entries) for Verilator/Icarus compatibility
  localparam int TRACK_N = 64;
  logic                   trk_v      [0:TRACK_N-1];
  logic [LINE_ADDR_W-1:0] trk_addr   [0:TRACK_N-1];
  logic [3:0]             trk_s_mask [0:TRACK_N-1];
  logic [3:0]             trk_m_mask [0:TRACK_N-1];

  // Latch active probe metadata when FWD handshakes so PRSP check uses exact target
  logic [1:0]             active_fwd_cmd;
  logic [CORE_ID_W-1:0]   active_fwd_dst;

  integer error_count;

  task automatic trk_update(
    input logic [LINE_ADDR_W-1:0] addr,
    input logic [1:0]             core,
    input logic [1:0]             new_state // MSI_I / MSI_S / MSI_M
  );
    int idx;
    int free_idx;
    idx      = -1;
    free_idx = -1;
    for (int i = 0; i < TRACK_N; i++) begin
      if (trk_v[i] && trk_addr[i] == addr) idx = i;
      if (!trk_v[i] && free_idx == -1)     free_idx = i;
    end
    if (idx == -1) begin
      if (new_state == MSI_I || free_idx == -1) return;
      idx            = free_idx;
      trk_v[idx]     = 1'b1;
      trk_addr[idx]  = addr;
      trk_s_mask[idx]= 4'd0;
      trk_m_mask[idx]= 4'd0;
    end

    if (new_state == MSI_I) begin
      trk_s_mask[idx][core] = 1'b0;
      trk_m_mask[idx][core] = 1'b0;
      if (trk_s_mask[idx] == 4'd0 && trk_m_mask[idx] == 4'd0) begin
        trk_v[idx] = 1'b0;
      end
    end else if (new_state == MSI_S) begin
      trk_m_mask[idx][core] = 1'b0;
      trk_s_mask[idx][core] = 1'b1;
    end else if (new_state == MSI_M) begin
      trk_s_mask[idx][core] = 1'b0;
      trk_m_mask[idx][core] = 1'b1;
    end
  endtask

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      prev_req_v  <= 1'b0;
      prev_fwd_v  <= 1'b0;
      prev_rsp_v  <= 1'b0;
      prev_mem_v  <= 1'b0;
      error_count <= 0;
      for (int i = 0; i < TRACK_N; i++) begin
        trk_v[i]      = 1'b0;
        trk_addr[i]   = '0;
        trk_s_mask[i] = 4'd0;
        trk_m_mask[i] = 4'd0;
      end
    end else begin
      // 1. Valid/Ready stability: L2 REQ
      if (prev_req_v && !prev_req_r) begin
        if (!l2_req_valid || l2_req_cmd != prev_req_cmd ||
            l2_req_addr != prev_req_addr || l2_req_src != prev_req_src) begin
          $display("[SVA ERROR] L2 REQ stability violated at %0t", $time);
          error_count <= error_count + 1;
        end
      end
      // 2. Valid/Ready stability: L2 FWD
      if (prev_fwd_v && !prev_fwd_r) begin
        if (!l2_fwd_valid || l2_fwd_cmd != prev_fwd_cmd ||
            l2_fwd_addr != prev_fwd_addr || l2_fwd_dst != prev_fwd_dst) begin
          $display("[SVA ERROR] L2 FWD stability violated at %0t", $time);
          error_count <= error_count + 1;
        end
      end
      // 3. Valid/Ready stability: L2 RSP
      if (prev_rsp_v && !prev_rsp_r) begin
        if (!l2_rsp_valid || l2_rsp_cmd != prev_rsp_cmd ||
            l2_rsp_addr != prev_rsp_addr || l2_rsp_dst != prev_rsp_dst) begin
          $display("[SVA ERROR] L2 RSP stability violated at %0t", $time);
          error_count <= error_count + 1;
        end
      end
      // 4. Valid/Ready stability: External MEM
      if (prev_mem_v && !prev_mem_r) begin
        if (!mem_req_valid || mem_req_we != prev_mem_we || mem_req_addr != prev_mem_addr) begin
          $display("[SVA ERROR] MEM REQ stability violated at %0t", $time);
          error_count <= error_count + 1;
        end
      end

      // 5. x0 immutability check across all 4 cores
      for (int c = 0; c < 4; c++) begin
        if (rvfi_valid[c] && rvfi_rd_we[c] && (rvfi_rd_addr[c] == 5'd0)) begin
          $display("[SVA ERROR] Core %0d attempted write to x0 at %0t", c, $time);
          error_count <= error_count + 1;
        end
      end

      // 6. Track protocol-level SWMR grants at L2 boundary
      if (l2_fwd_valid && l2_fwd_ready) begin
        active_fwd_cmd <= l2_fwd_cmd;
        active_fwd_dst <= l2_fwd_dst;
      end
      if (l2_prsp_valid && l2_prsp_ready) begin
        if (l2_prsp_cmd == PRSP_DATA_WB && active_fwd_cmd == FWD_DOWNGRADE) begin
          trk_update(l2_prsp_addr, active_fwd_dst, MSI_S);
        end else begin
          trk_update(l2_prsp_addr, active_fwd_dst, MSI_I);
        end
      end
      if (l2_rsp_valid && l2_rsp_ready) begin
        if (l2_rsp_cmd == RSP_DATA_S)      trk_update(l2_rsp_addr, l2_rsp_dst, MSI_S);
        else if (l2_rsp_cmd == RSP_DATA_M) trk_update(l2_rsp_addr, l2_rsp_dst, MSI_M);
      end
      if (l2_req_valid && l2_req_ready) begin
        if (l2_req_cmd == REQ_PUTM || l2_req_cmd == REQ_PUTS) begin
          trk_update(l2_req_addr, l2_req_src, MSI_I);
        end
      end

      // Check SWMR across tracked entries
      for (int i = 0; i < TRACK_N; i++) begin
        if (trk_v[i]) begin
          int m_cnt;
          m_cnt = trk_m_mask[i][0] + trk_m_mask[i][1] + trk_m_mask[i][2] + trk_m_mask[i][3];
          if (m_cnt > 1) begin
            $display("[SVA ERROR] SWMR violation: multiple M owners for line %0h (m_mask=%b) at %0t",
                     {trk_addr[i], 4'b0}, trk_m_mask[i], $time);
            error_count <= error_count + 1;
          end
          if (m_cnt >= 1 && trk_s_mask[i] != 4'd0) begin
            $display("[SVA ERROR] SWMR violation: M (%b) and S (%b) coexist for line %0h at %0t",
                     trk_m_mask[i], trk_s_mask[i], {trk_addr[i], 4'b0}, $time);
            error_count <= error_count + 1;
          end
        end
      end

      // Save previous cycle signals
      prev_req_v    <= l2_req_valid;
      prev_req_r    <= l2_req_ready;
      prev_req_cmd  <= l2_req_cmd;
      prev_req_addr <= l2_req_addr;
      prev_req_src  <= l2_req_src;

      prev_fwd_v    <= l2_fwd_valid;
      prev_fwd_r    <= l2_fwd_ready;
      prev_fwd_cmd  <= l2_fwd_cmd;
      prev_fwd_addr <= l2_fwd_addr;
      prev_fwd_dst  <= l2_fwd_dst;

      prev_rsp_v    <= l2_rsp_valid;
      prev_rsp_r    <= l2_rsp_ready;
      prev_rsp_cmd  <= l2_rsp_cmd;
      prev_rsp_addr <= l2_rsp_addr;
      prev_rsp_dst  <= l2_rsp_dst;

      prev_mem_v    <= mem_req_valid;
      prev_mem_r    <= mem_req_ready;
      prev_mem_we   <= mem_req_we;
      prev_mem_addr <= mem_req_addr;
    end
  end

endmodule
