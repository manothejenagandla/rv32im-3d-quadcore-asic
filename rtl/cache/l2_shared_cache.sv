// ============================================================================
// File: l2_shared_cache.sv
// Project: rv32im_3d_quadcore
// Description: Shared Public Cache (L2 LLC) — default 128 KB, 4-way
//              set-associative, 16-byte lines, Tree-PLRU, write-back,
//              inclusive directory-based MSI coherence across 4 chiplets.
//
//              Race-free single-transaction blocking directory FSM:
//                - Maintains exact sharers[3:0] and owner[1:0] per line
//                - Back-invalidates L1D sharers/owner on L2 eviction
//                - Resolves PUTM vs FWD_FLUSH_INV and GETM vs FWD_INV races
//                - Ensures L1I fetches see dirty lines in any L1D (for FENCE.I)
// ============================================================================

module l2_shared_cache
  import soc_pkg::*;
#(
  parameter int CACHE_BYTES = 131072, // 128 KB default
  parameter int WAYS        = 4,
  parameter int LINE_B      = LINE_BYTES,
  parameter int SETS        = CACHE_BYTES / (WAYS * LINE_B),
  parameter int IDX_W       = (SETS > 1) ? $clog2(SETS) : 1,
  parameter int OFF_W       = $clog2(LINE_B),
  parameter int TAG_W       = XLEN - IDX_W - OFF_W
) (
  input  logic                   clk,
  input  logic                   rst_n,

  // Router -> L2 REQ Channel
  input  logic                   req_valid,
  input  logic [2:0]             req_cmd,
  input  logic [LINE_ADDR_W-1:0] req_addr,
  input  logic [LINE_BITS-1:0]   req_data,
  input  logic [CORE_ID_W-1:0]   req_src,
  output logic                   req_ready,

  // L2 -> Router FWD Channel
  output logic                   fwd_valid,
  output logic [1:0]             fwd_cmd,
  output logic [LINE_ADDR_W-1:0] fwd_addr,
  output logic [CORE_ID_W-1:0]   fwd_dst,
  input  logic                   fwd_ready,

  // Router -> L2 PRSP Channel
  input  logic                   prsp_valid,
  input  logic [1:0]             prsp_cmd,
  input  logic [LINE_ADDR_W-1:0] prsp_addr,
  input  logic [LINE_BITS-1:0]   prsp_data,
  input  logic [CORE_ID_W-1:0]   prsp_src,
  output logic                   prsp_ready,

  // L2 -> Router RSP Channel
  output logic                   rsp_valid,
  output logic [2:0]             rsp_cmd,
  output logic [LINE_ADDR_W-1:0] rsp_addr,
  output logic [LINE_BITS-1:0]   rsp_data,
  output logic [CORE_ID_W-1:0]   rsp_dst,
  input  logic                   rsp_ready,

  // External Main Memory Interface (128-bit cache-line port)
  output logic                   mem_req_valid,
  output logic                   mem_req_we,
  output logic [LINE_ADDR_W-1:0] mem_req_addr,
  output logic [LINE_BITS-1:0]   mem_req_wdata,
  input  logic                   mem_req_ready,
  input  logic                   mem_rsp_valid,
  input  logic [LINE_BITS-1:0]   mem_rsp_rdata,

  // Performance / DV Coverage Counters
  output logic                   perf_hit_o,
  output logic                   perf_miss_o,
  output logic                   perf_evict_o
);

  typedef enum logic [3:0] {
    L2_IDLE           = 4'd0,
    L2_LOOKUP         = 4'd1,
    L2_FWD_SEND       = 4'd2,
    L2_FWD_WAIT       = 4'd3,
    L2_EVICT_MEM_REQ  = 4'd4,
    L2_EVICT_MEM_WAIT = 4'd5,
    L2_FILL_MEM_REQ   = 4'd6,
    L2_FILL_MEM_WAIT  = 4'd7,
    L2_WRITE_SRAM     = 4'd8,
    L2_SEND_RSP       = 4'd9
  } l2_state_e;

  l2_state_e state_q;
  l2_state_e after_fwd_state_q;

  // Inclusive Directory State (FF arrays for fast coherence check & SVA)
  logic [1:0]             dir_state_q   [0:WAYS-1][0:SETS-1];
  logic                   dir_dirty_q   [0:WAYS-1][0:SETS-1];
  logic [NUM_CORES-1:0]   dir_sharers_q [0:WAYS-1][0:SETS-1];
  logic [CORE_ID_W-1:0]   dir_owner_q   [0:WAYS-1][0:SETS-1];
  logic [2:0]             plru_q        [0:SETS-1];

  // Latched active transaction
  logic [2:0]             req_cmd_q;
  logic [LINE_ADDR_W-1:0] req_addr_q;
  logic [LINE_BITS-1:0]   req_data_q;
  logic [CORE_ID_W-1:0]   req_src_q;

  logic [IDX_W-1:0] req_idx;
  logic [TAG_W-1:0] req_tag;
  assign req_idx = req_addr_q[IDX_W-1:0];
  assign req_tag = req_addr_q[LINE_ADDR_W-1 -: TAG_W];

  // Active target / victim metadata
  logic [1:0]             target_way_q;
  logic [LINE_ADDR_W-1:0] evict_addr_q;
  logic [LINE_BITS-1:0]   line_buf_q;
  logic                   evict_dirty_q;
  logic                   is_evict_fwd_q;

  // Probe iteration state
  logic [NUM_CORES-1:0]   inv_mask_q;
  logic [1:0]             fwd_cmd_q;
  logic [LINE_ADDR_W-1:0] fwd_addr_q;
  logic [CORE_ID_W-1:0]   fwd_dst_q;

  // Response buffer
  logic [2:0]             rsp_cmd_q;
  logic [LINE_ADDR_W-1:0] rsp_addr_q;
  logic [CORE_ID_W-1:0]   rsp_dst_q;

  // SRAM macros (4 ways)
  logic [WAYS-1:0]      tag_en, tag_we;
  logic [IDX_W-1:0]     tag_addr;
  logic [TAG_W-1:0]     tag_wdata;
  logic [TAG_W-1:0]     tag_rdata [0:WAYS-1];

  logic [WAYS-1:0]      data_en, data_we;
  logic [IDX_W-1:0]     data_addr;
  logic [LINE_BITS-1:0] data_wdata;
  logic [LINE_BITS-1:0] data_rdata [0:WAYS-1];

  genvar g;
  generate
    for (g = 0; g < WAYS; g++) begin : gen_l2_ways
      sram_macro_1rw #(
        .DEPTH  (SETS),
        .DATA_W (TAG_W),
        .BE_W   (1)
      ) u_tag_sram (
        .clk   (clk),
        .en    (tag_en[g]),
        .we    (tag_we[g]),
        .be    (1'b1),
        .addr  (tag_addr),
        .wdata (tag_wdata),
        .rdata (tag_rdata[g])
      );

      sram_macro_1rw #(
        .DEPTH  (SETS),
        .DATA_W (LINE_BITS)
      ) u_data_sram (
        .clk   (clk),
        .en    (data_en[g]),
        .we    (data_we[g]),
        .be    ({LINE_B{1'b1}}),
        .addr  (data_addr),
        .wdata (data_wdata),
        .rdata (data_rdata[g])
      );
    end
  endgenerate

  // Hit detection
  logic       hit;
  logic [1:0] hit_way;
  always_comb begin
    hit     = 1'b0;
    hit_way = 2'd0;
    for (int w = 0; w < WAYS; w++) begin
      if ((dir_state_q[w][req_idx] != MSI_I) && (tag_rdata[w] == req_tag)) begin
        hit     = 1'b1;
        hit_way = w[1:0];
      end
    end
  end

  // Tree-PLRU victim selection
  logic [1:0] victim_way;
  always_comb begin
    if (dir_state_q[0][req_idx] == MSI_I)      victim_way = 2'd0;
    else if (dir_state_q[1][req_idx] == MSI_I) victim_way = 2'd1;
    else if (dir_state_q[2][req_idx] == MSI_I) victim_way = 2'd2;
    else if (dir_state_q[3][req_idx] == MSI_I) victim_way = 2'd3;
    else begin
      if (!plru_q[req_idx][0])
        victim_way = plru_q[req_idx][1] ? 2'd1 : 2'd0;
      else
        victim_way = plru_q[req_idx][2] ? 2'd3 : 2'd2;
    end
  end

  // Helper: pick lowest set bit in a 4-bit mask
  function automatic logic [1:0] first_core(input logic [3:0] mask);
    if (mask[0])      return 2'd0;
    else if (mask[1]) return 2'd1;
    else if (mask[2]) return 2'd2;
    else              return 2'd3;
  endfunction

  // Helper: update 3-bit tree-PLRU for accessed way
  function automatic logic [2:0] plru_update(input logic [2:0] cur, input logic [1:0] w);
    logic [2:0] nxt;
    nxt    = cur;
    nxt[0] = ~w[1];
    if (!w[1]) nxt[1] = ~w[0];
    else       nxt[2] = ~w[0];
    return nxt;
  endfunction

  // Handshake outputs
  assign req_ready  = (state_q == L2_IDLE);
  assign fwd_valid  = (state_q == L2_FWD_SEND);
  assign fwd_cmd    = fwd_cmd_q;
  assign fwd_addr   = fwd_addr_q;
  assign fwd_dst    = fwd_dst_q;
  assign prsp_ready = (state_q == L2_FWD_WAIT);

  assign rsp_valid  = (state_q == L2_SEND_RSP);
  assign rsp_cmd    = rsp_cmd_q;
  assign rsp_addr   = rsp_addr_q;
  assign rsp_data   = line_buf_q;
  assign rsp_dst    = rsp_dst_q;

  assign mem_req_valid = (state_q == L2_EVICT_MEM_REQ) || (state_q == L2_FILL_MEM_REQ);
  assign mem_req_we    = (state_q == L2_EVICT_MEM_REQ);
  assign mem_req_addr  = (state_q == L2_EVICT_MEM_REQ) ? evict_addr_q : req_addr_q;
  assign mem_req_wdata = line_buf_q;

  // SRAM drive mux
  always_comb begin
    tag_en     = '0;
    tag_we     = '0;
    tag_addr   = req_idx;
    tag_wdata  = req_tag;
    data_en    = '0;
    data_we    = '0;
    data_addr  = req_idx;
    data_wdata = line_buf_q;

    if (state_q == L2_IDLE && req_valid) begin
      tag_en    = 4'b1111;
      tag_addr  = req_addr[IDX_W-1:0];
      data_en   = 4'b1111;
      data_addr = req_addr[IDX_W-1:0];
    end else if (state_q == L2_WRITE_SRAM) begin
      tag_en[target_way_q]  = 1'b1;
      tag_we[target_way_q]  = 1'b1;
      tag_addr              = req_idx;
      tag_wdata             = req_tag;
      data_en[target_way_q] = 1'b1;
      data_we[target_way_q] = 1'b1;
      data_addr             = req_idx;
      data_wdata            = line_buf_q;
    end
  end

  // Main FSM
  logic [3:0] other_sharers;
  always_comb begin
    other_sharers = dir_sharers_q[hit_way][req_idx] & ~(4'b0001 << req_src_q);
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q           <= L2_IDLE;
      after_fwd_state_q <= L2_IDLE;
      req_cmd_q         <= 3'd0;
      req_addr_q        <= '0;
      req_data_q        <= '0;
      req_src_q         <= '0;
      target_way_q      <= 2'd0;
      evict_addr_q      <= '0;
      line_buf_q        <= '0;
      evict_dirty_q     <= 1'b0;
      is_evict_fwd_q    <= 1'b0;
      inv_mask_q        <= 4'd0;
      fwd_cmd_q         <= 2'd0;
      fwd_addr_q        <= '0;
      fwd_dst_q         <= 2'd0;
      rsp_cmd_q         <= 3'd0;
      rsp_addr_q        <= '0;
      rsp_dst_q         <= 2'd0;
      perf_hit_o        <= 1'b0;
      perf_miss_o       <= 1'b0;
      perf_evict_o      <= 1'b0;
      for (int s = 0; s < SETS; s++) begin
        plru_q[s] <= 3'd0;
        for (int w = 0; w < WAYS; w++) begin
          dir_state_q[w][s]   <= MSI_I;
          dir_dirty_q[w][s]   <= 1'b0;
          dir_sharers_q[w][s] <= 4'd0;
          dir_owner_q[w][s]   <= 2'd0;
        end
      end
    end else begin
      perf_hit_o   <= 1'b0;
      perf_miss_o  <= 1'b0;
      perf_evict_o <= 1'b0;

      case (state_q)
        L2_IDLE: begin
          if (req_valid) begin
            req_cmd_q  <= req_cmd;
            req_addr_q <= req_addr;
            req_data_q <= req_data;
            req_src_q  <= req_src;
            state_q    <= L2_LOOKUP;
          end
        end

        L2_LOOKUP: begin
          rsp_addr_q <= req_addr_q;
          rsp_dst_q  <= req_src_q;

          case (req_cmd_q)
            // ---- Dirty writeback (PUTM) ----
            REQ_PUTM: begin
              if (hit && (dir_state_q[hit_way][req_idx] == MSI_M) &&
                  (dir_owner_q[hit_way][req_idx] == req_src_q)) begin
                target_way_q                  <= hit_way;
                line_buf_q                    <= req_data_q;
                dir_state_q[hit_way][req_idx] <= MSI_S;
                dir_sharers_q[hit_way][req_idx] <= 4'd0;
                dir_dirty_q[hit_way][req_idx] <= 1'b1;
                plru_q[req_idx]               <= plru_update(plru_q[req_idx], hit_way);
                rsp_cmd_q                     <= RSP_PUT_ACK;
                state_q                       <= L2_WRITE_SRAM;
              end else begin
                // Stale PUTM (already superseded by FWD_FLUSH_INV) -> safe ACK
                rsp_cmd_q <= RSP_PUT_ACK;
                state_q   <= L2_SEND_RSP;
              end
            end

            // ---- Clean eviction notice (PUTS) ----
            REQ_PUTS: begin
              if (hit && (dir_state_q[hit_way][req_idx] == MSI_S)) begin
                dir_sharers_q[hit_way][req_idx][req_src_q] <= 1'b0;
              end
              rsp_cmd_q <= RSP_PUT_ACK;
              state_q   <= L2_SEND_RSP;
            end

            // ---- Instruction fetch (L1I) ----
            REQ_IC_FETCH: begin
              if (hit) begin
                perf_hit_o      <= 1'b1;
                target_way_q    <= hit_way;
                line_buf_q      <= data_rdata[hit_way];
                plru_q[req_idx] <= plru_update(plru_q[req_idx], hit_way);
                rsp_cmd_q       <= RSP_IC_DATA;

                if (dir_state_q[hit_way][req_idx] == MSI_M) begin
                  // Downgrade owner so L1I gets the latest written instructions
                  is_evict_fwd_q    <= 1'b0;
                  fwd_cmd_q         <= FWD_DOWNGRADE;
                  fwd_addr_q        <= req_addr_q;
                  fwd_dst_q         <= dir_owner_q[hit_way][req_idx];
                  inv_mask_q        <= 4'd0;
                  after_fwd_state_q <= L2_WRITE_SRAM;
                  dir_state_q[hit_way][req_idx]   <= MSI_S;
                  dir_dirty_q[hit_way][req_idx]   <= 1'b1;
                  dir_sharers_q[hit_way][req_idx] <= (4'b0001 << dir_owner_q[hit_way][req_idx]);
                  state_q           <= L2_FWD_SEND;
                end else begin
                  state_q <= L2_SEND_RSP;
                end
              end else begin
                perf_miss_o  <= 1'b1;
                target_way_q <= victim_way;
                rsp_cmd_q    <= RSP_IC_DATA;
                if (dir_state_q[victim_way][req_idx] != MSI_I) begin
                  perf_evict_o  <= 1'b1;
                  evict_addr_q  <= {tag_rdata[victim_way], req_idx};
                  line_buf_q    <= data_rdata[victim_way];
                  evict_dirty_q <= dir_dirty_q[victim_way][req_idx];
                  is_evict_fwd_q <= 1'b1;
                  fwd_addr_q    <= {tag_rdata[victim_way], req_idx};
                  if (dir_state_q[victim_way][req_idx] == MSI_M) begin
                    fwd_cmd_q         <= FWD_FLUSH_INV;
                    fwd_dst_q         <= dir_owner_q[victim_way][req_idx];
                    inv_mask_q        <= 4'd0;
                    after_fwd_state_q <= L2_EVICT_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else if (dir_sharers_q[victim_way][req_idx] != 4'd0) begin
                    fwd_cmd_q         <= FWD_INV;
                    fwd_dst_q         <= first_core(dir_sharers_q[victim_way][req_idx]);
                    inv_mask_q        <= dir_sharers_q[victim_way][req_idx] &
                                         ~(4'b0001 << first_core(dir_sharers_q[victim_way][req_idx]));
                    after_fwd_state_q <= dir_dirty_q[victim_way][req_idx] ?
                                         L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else begin
                    dir_state_q[victim_way][req_idx] <= MSI_I;
                    state_q <= dir_dirty_q[victim_way][req_idx] ?
                               L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                  end
                end else begin
                  state_q <= L2_FILL_MEM_REQ;
                end
              end
            end

            // ---- L1D Read Miss (GETS) ----
            REQ_GETS: begin
              if (hit) begin
                perf_hit_o      <= 1'b1;
                target_way_q    <= hit_way;
                line_buf_q      <= data_rdata[hit_way];
                plru_q[req_idx] <= plru_update(plru_q[req_idx], hit_way);
                rsp_cmd_q       <= RSP_DATA_S;

                if (dir_state_q[hit_way][req_idx] == MSI_M) begin
                  is_evict_fwd_q    <= 1'b0;
                  fwd_cmd_q         <= FWD_DOWNGRADE;
                  fwd_addr_q        <= req_addr_q;
                  fwd_dst_q         <= dir_owner_q[hit_way][req_idx];
                  inv_mask_q        <= 4'd0;
                  after_fwd_state_q <= L2_WRITE_SRAM;
                  dir_state_q[hit_way][req_idx]   <= MSI_S;
                  dir_dirty_q[hit_way][req_idx]   <= 1'b1;
                  dir_sharers_q[hit_way][req_idx] <= (4'b0001 << dir_owner_q[hit_way][req_idx]) |
                                                     (4'b0001 << req_src_q);
                  state_q           <= L2_FWD_SEND;
                end else begin
                  dir_sharers_q[hit_way][req_idx][req_src_q] <= 1'b1;
                  state_q <= L2_SEND_RSP;
                end
              end else begin
                perf_miss_o  <= 1'b1;
                target_way_q <= victim_way;
                rsp_cmd_q    <= RSP_DATA_S;
                if (dir_state_q[victim_way][req_idx] != MSI_I) begin
                  perf_evict_o   <= 1'b1;
                  evict_addr_q   <= {tag_rdata[victim_way], req_idx};
                  line_buf_q     <= data_rdata[victim_way];
                  evict_dirty_q  <= dir_dirty_q[victim_way][req_idx];
                  is_evict_fwd_q <= 1'b1;
                  fwd_addr_q     <= {tag_rdata[victim_way], req_idx};
                  if (dir_state_q[victim_way][req_idx] == MSI_M) begin
                    fwd_cmd_q         <= FWD_FLUSH_INV;
                    fwd_dst_q         <= dir_owner_q[victim_way][req_idx];
                    inv_mask_q        <= 4'd0;
                    after_fwd_state_q <= L2_EVICT_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else if (dir_sharers_q[victim_way][req_idx] != 4'd0) begin
                    fwd_cmd_q         <= FWD_INV;
                    fwd_dst_q         <= first_core(dir_sharers_q[victim_way][req_idx]);
                    inv_mask_q        <= dir_sharers_q[victim_way][req_idx] &
                                         ~(4'b0001 << first_core(dir_sharers_q[victim_way][req_idx]));
                    after_fwd_state_q <= dir_dirty_q[victim_way][req_idx] ?
                                         L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else begin
                    dir_state_q[victim_way][req_idx] <= MSI_I;
                    state_q <= dir_dirty_q[victim_way][req_idx] ?
                               L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                  end
                end else begin
                  state_q <= L2_FILL_MEM_REQ;
                end
              end
            end

            // ---- L1D Write Miss / Upgrade (GETM) ----
            REQ_GETM: begin
              if (hit) begin
                perf_hit_o      <= 1'b1;
                target_way_q    <= hit_way;
                line_buf_q      <= data_rdata[hit_way];
                plru_q[req_idx] <= plru_update(plru_q[req_idx], hit_way);
                rsp_cmd_q       <= RSP_DATA_M;

                if (dir_state_q[hit_way][req_idx] == MSI_M) begin
                  if (dir_owner_q[hit_way][req_idx] != req_src_q) begin
                    is_evict_fwd_q    <= 1'b0;
                    fwd_cmd_q         <= FWD_FLUSH_INV;
                    fwd_addr_q        <= req_addr_q;
                    fwd_dst_q         <= dir_owner_q[hit_way][req_idx];
                    inv_mask_q        <= 4'd0;
                    after_fwd_state_q <= L2_WRITE_SRAM;
                    dir_owner_q[hit_way][req_idx]   <= req_src_q;
                    dir_dirty_q[hit_way][req_idx]   <= 1'b1;
                    dir_sharers_q[hit_way][req_idx] <= 4'd0;
                    state_q           <= L2_FWD_SEND;
                  end else begin
                    state_q <= L2_SEND_RSP;
                  end
                end else begin
                  // Hit in S: invalidate all OTHER sharers, then grant M
                  dir_state_q[hit_way][req_idx]   <= MSI_M;
                  dir_owner_q[hit_way][req_idx]   <= req_src_q;
                  dir_dirty_q[hit_way][req_idx]   <= 1'b1;
                  dir_sharers_q[hit_way][req_idx] <= 4'd0;
                  if (other_sharers != 4'd0) begin
                    is_evict_fwd_q    <= 1'b0;
                    fwd_cmd_q         <= FWD_INV;
                    fwd_addr_q        <= req_addr_q;
                    fwd_dst_q         <= first_core(other_sharers);
                    inv_mask_q        <= other_sharers & ~(4'b0001 << first_core(other_sharers));
                    after_fwd_state_q <= L2_SEND_RSP;
                    state_q           <= L2_FWD_SEND;
                  end else begin
                    state_q <= L2_SEND_RSP;
                  end
                end
              end else begin
                perf_miss_o  <= 1'b1;
                target_way_q <= victim_way;
                rsp_cmd_q    <= RSP_DATA_M;
                if (dir_state_q[victim_way][req_idx] != MSI_I) begin
                  perf_evict_o   <= 1'b1;
                  evict_addr_q   <= {tag_rdata[victim_way], req_idx};
                  line_buf_q     <= data_rdata[victim_way];
                  evict_dirty_q  <= dir_dirty_q[victim_way][req_idx];
                  is_evict_fwd_q <= 1'b1;
                  fwd_addr_q     <= {tag_rdata[victim_way], req_idx};
                  if (dir_state_q[victim_way][req_idx] == MSI_M) begin
                    fwd_cmd_q         <= FWD_FLUSH_INV;
                    fwd_dst_q         <= dir_owner_q[victim_way][req_idx];
                    inv_mask_q        <= 4'd0;
                    after_fwd_state_q <= L2_EVICT_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else if (dir_sharers_q[victim_way][req_idx] != 4'd0) begin
                    fwd_cmd_q         <= FWD_INV;
                    fwd_dst_q         <= first_core(dir_sharers_q[victim_way][req_idx]);
                    inv_mask_q        <= dir_sharers_q[victim_way][req_idx] &
                                         ~(4'b0001 << first_core(dir_sharers_q[victim_way][req_idx]));
                    after_fwd_state_q <= dir_dirty_q[victim_way][req_idx] ?
                                         L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                    state_q           <= L2_FWD_SEND;
                  end else begin
                    dir_state_q[victim_way][req_idx] <= MSI_I;
                    state_q <= dir_dirty_q[victim_way][req_idx] ?
                               L2_EVICT_MEM_REQ : L2_FILL_MEM_REQ;
                  end
                end else begin
                  state_q <= L2_FILL_MEM_REQ;
                end
              end
            end

            default: state_q <= L2_IDLE;
          endcase
        end

        L2_FWD_SEND: begin
          if (fwd_ready) begin
            state_q <= L2_FWD_WAIT;
          end
        end

        L2_FWD_WAIT: begin
          if (prsp_valid) begin
            if (prsp_cmd == PRSP_DATA_WB) begin
              line_buf_q    <= prsp_data;
              evict_dirty_q <= 1'b1;
            end
            if (inv_mask_q != 4'd0) begin
              fwd_dst_q  <= first_core(inv_mask_q);
              inv_mask_q <= inv_mask_q & ~(4'b0001 << first_core(inv_mask_q));
              state_q    <= L2_FWD_SEND;
            end else begin
              if (is_evict_fwd_q) begin
                dir_state_q[target_way_q][req_idx]   <= MSI_I;
                dir_dirty_q[target_way_q][req_idx]   <= 1'b0;
                dir_sharers_q[target_way_q][req_idx] <= 4'd0;
              end
              state_q <= after_fwd_state_q;
            end
          end
        end

        L2_EVICT_MEM_REQ: begin
          if (mem_req_ready) begin
            state_q <= L2_EVICT_MEM_WAIT;
          end
        end

        L2_EVICT_MEM_WAIT: begin
          if (mem_rsp_valid) begin
            dir_state_q[target_way_q][req_idx]   <= MSI_I;
            dir_dirty_q[target_way_q][req_idx]   <= 1'b0;
            dir_sharers_q[target_way_q][req_idx] <= 4'd0;
            state_q <= L2_FILL_MEM_REQ;
          end
        end

        L2_FILL_MEM_REQ: begin
          if (mem_req_ready) begin
            state_q <= L2_FILL_MEM_WAIT;
          end
        end

        L2_FILL_MEM_WAIT: begin
          if (mem_rsp_valid) begin
            line_buf_q      <= mem_rsp_rdata;
            plru_q[req_idx] <= plru_update(plru_q[req_idx], target_way_q);
            if (req_cmd_q == REQ_GETM) begin
              dir_state_q[target_way_q][req_idx]   <= MSI_M;
              dir_owner_q[target_way_q][req_idx]   <= req_src_q;
              dir_dirty_q[target_way_q][req_idx]   <= 1'b1;
              dir_sharers_q[target_way_q][req_idx] <= 4'd0;
            end else if (req_cmd_q == REQ_GETS) begin
              dir_state_q[target_way_q][req_idx]   <= MSI_S;
              dir_dirty_q[target_way_q][req_idx]   <= 1'b0;
              dir_sharers_q[target_way_q][req_idx] <= (4'b0001 << req_src_q);
            end else begin
              // REQ_IC_FETCH
              dir_state_q[target_way_q][req_idx]   <= MSI_S;
              dir_dirty_q[target_way_q][req_idx]   <= 1'b0;
              dir_sharers_q[target_way_q][req_idx] <= 4'd0;
            end
            state_q <= L2_WRITE_SRAM;
          end
        end

        L2_WRITE_SRAM: begin
          state_q <= L2_SEND_RSP;
        end

        L2_SEND_RSP: begin
          if (rsp_ready) begin
            state_q <= L2_IDLE;
          end
        end

        default: state_q <= L2_IDLE;
      endcase
    end
  end

endmodule
