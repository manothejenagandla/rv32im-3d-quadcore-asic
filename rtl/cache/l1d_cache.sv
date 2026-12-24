// ============================================================================
// File: l1d_cache.sv
// Project: rv32im_3d_quadcore
// Description: Parameterized private L1 Data Cache (default 8 KB, 2-way
//              set-associative, 16-byte lines, PLRU, write-back).
//              Implements race-safe MSI coherence protocol with inclusive L2:
//                - FWD probes prioritized over CPU requests
//                - FWD probes serviced even while waiting on RSP / PUT_ACK
//                - Handles PUTM vs FWD_FLUSH_INV and GETM vs FWD_INV races
//                - Data & Tag arrays backed by synchronous 1RW SRAM macros
// ============================================================================

module l1d_cache
  import soc_pkg::*;
#(
  parameter int CACHE_BYTES = 8192,
  parameter int WAYS        = 2,
  parameter int LINE_B      = LINE_BYTES,
  parameter int SETS        = CACHE_BYTES / (WAYS * LINE_B),
  parameter int IDX_W       = (SETS > 1) ? $clog2(SETS) : 1,
  parameter int OFF_W       = $clog2(LINE_B),
  parameter int TAG_W       = XLEN - IDX_W - OFF_W
) (
  input  logic                   clk,
  input  logic                   rst_n,

  // CPU Data Interface
  input  logic                   cpu_req_valid,
  input  logic                   cpu_req_we,
  input  logic [31:0]            cpu_req_addr,
  input  logic [31:0]            cpu_req_wdata,
  input  logic [3:0]             cpu_req_be,
  output logic                   cpu_req_ready,
  output logic                   cpu_rsp_valid,
  output logic [31:0]            cpu_rsp_rdata,

  // D2D REQ Channel (L1D -> L2)
  output logic                   d2d_req_valid,
  output logic [2:0]             d2d_req_cmd,
  output logic [LINE_ADDR_W-1:0] d2d_req_addr,
  output logic [LINE_BITS-1:0]   d2d_req_data,
  input  logic                   d2d_req_ready,

  // D2D FWD Channel (L2 -> L1D probe)
  input  logic                   d2d_fwd_valid,
  input  logic [1:0]             d2d_fwd_cmd,
  input  logic [LINE_ADDR_W-1:0] d2d_fwd_addr,
  output logic                   d2d_fwd_ready,

  // D2D PRSP Channel (L1D -> L2 probe response)
  output logic                   d2d_prsp_valid,
  output logic [1:0]             d2d_prsp_cmd,
  output logic [LINE_ADDR_W-1:0] d2d_prsp_addr,
  output logic [LINE_BITS-1:0]   d2d_prsp_data,
  input  logic                   d2d_prsp_ready,

  // D2D RSP Channel (L2 -> L1D response)
  input  logic                   d2d_rsp_valid,
  input  logic [2:0]             d2d_rsp_cmd,
  input  logic [LINE_ADDR_W-1:0] d2d_rsp_addr,
  input  logic [LINE_BITS-1:0]   d2d_rsp_data,
  output logic                   d2d_rsp_ready,

  // Performance / DV Coverage Counters (pulse on events)
  output logic                   perf_hit_o,
  output logic                   perf_miss_o,
  output logic                   perf_wb_o
);

  typedef enum logic [3:0] {
    LD_IDLE       = 4'd0,
    LD_CPU_LOOKUP = 4'd1,
    LD_WB_REQ     = 4'd2,
    LD_WB_WAIT    = 4'd3,
    LD_MISS_REQ   = 4'd4,
    LD_MISS_WAIT  = 4'd5,
    LD_FWD_LOOKUP = 4'd6,
    LD_FWD_SEND   = 4'd7,
    LD_PUTS_REQ   = 4'd8,
    LD_PUTS_WAIT  = 4'd9
  } ld_state_e;

  ld_state_e state_q;
  ld_state_e saved_state_q;

  // MSI state bits in flip-flops (for fast status checks & SVA observability)
  logic [1:0] msi_state_q [0:WAYS-1][0:SETS-1];
  logic       lru_q       [0:SETS-1]; // 0 => way 0 is victim; 1 => way 1 is victim

  // Latched CPU request
  logic        cpu_we_q;
  logic [31:0] cpu_addr_q;
  logic [31:0] cpu_wdata_q;
  logic [3:0]  cpu_be_q;
  logic        target_way_q;

  logic [IDX_W-1:0]       cpu_idx;
  logic [TAG_W-1:0]       cpu_tag;
  logic [1:0]             cpu_word_off;
  logic [LINE_ADDR_W-1:0] cpu_line_addr;

  assign cpu_idx       = cpu_addr_q[OFF_W +: IDX_W];
  assign cpu_tag       = cpu_addr_q[31 -: TAG_W];
  assign cpu_word_off  = cpu_addr_q[3:2];
  assign cpu_line_addr = cpu_addr_q[31:OFF_W];

  // Latched victim writeback (retained until RSP_PUT_ACK to resolve races)
  logic                   wb_pending_q;
  logic [LINE_ADDR_W-1:0] wb_addr_q;
  logic [LINE_BITS-1:0]   wb_data_q;

  // Latched clean eviction (PUTS)
  logic [LINE_ADDR_W-1:0] puts_addr_q;

  // Latched FWD probe
  logic [1:0]             fwd_cmd_q;
  logic [LINE_ADDR_W-1:0] fwd_addr_q;
  logic [IDX_W-1:0]       fwd_idx;
  logic [TAG_W-1:0]       fwd_tag;

  assign fwd_idx = fwd_addr_q[IDX_W-1:0];
  assign fwd_tag = fwd_addr_q[LINE_ADDR_W-1 -: TAG_W];

  // Latched PRSP message
  logic [1:0]             prsp_cmd_q;
  logic [LINE_ADDR_W-1:0] prsp_addr_q;
  logic [LINE_BITS-1:0]   prsp_data_q;

  // Decoupled registered REQ output buffer (guarantees valid/ready stability
  // while FWD probes are ALWAYS accepted in WAIT states — breaks REQ->FWD deadlock!)
  logic                   req_buf_vld_q;
  logic [2:0]             req_buf_cmd_q;
  logic [LINE_ADDR_W-1:0] req_buf_addr_q;
  logic [LINE_BITS-1:0]   req_buf_data_q;

  // SRAM macros (per-way tag & data)
  logic [WAYS-1:0]      tag_en, tag_we;
  logic [IDX_W-1:0]     tag_addr;
  logic [TAG_W-1:0]     tag_wdata;
  logic [TAG_W-1:0]     tag_rdata [0:WAYS-1];

  logic [WAYS-1:0]      data_en, data_we;
  logic [LINE_B-1:0]    data_be;
  logic [IDX_W-1:0]     data_addr;
  logic [LINE_BITS-1:0] data_wdata;
  logic [LINE_BITS-1:0] data_rdata [0:WAYS-1];

  genvar g;
  generate
    for (g = 0; g < WAYS; g++) begin : gen_ways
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
        .be    (data_be),
        .addr  (data_addr),
        .wdata (data_wdata),
        .rdata (data_rdata[g])
      );
    end
  endgenerate

  // Hit detection helpers
  logic cpu_hit0, cpu_hit1, cpu_hit;
  logic cpu_hit_way;
  assign cpu_hit0    = (msi_state_q[0][cpu_idx] != MSI_I) && (tag_rdata[0] == cpu_tag);
  assign cpu_hit1    = (msi_state_q[1][cpu_idx] != MSI_I) && (tag_rdata[1] == cpu_tag);
  assign cpu_hit     = cpu_hit0 || cpu_hit1;
  assign cpu_hit_way = cpu_hit1 ? 1'b1 : 1'b0;

  logic fwd_hit0, fwd_hit1, fwd_hit;
  logic fwd_hit_way;
  assign fwd_hit0    = (msi_state_q[0][fwd_idx] != MSI_I) && (tag_rdata[0] == fwd_tag);
  assign fwd_hit1    = (msi_state_q[1][fwd_idx] != MSI_I) && (tag_rdata[1] == fwd_tag);
  assign fwd_hit     = fwd_hit0 || fwd_hit1;
  assign fwd_hit_way = fwd_hit1 ? 1'b1 : 1'b0;

  // Victim selection
  logic victim_way;
  always_comb begin
    if (msi_state_q[0][cpu_idx] == MSI_I)      victim_way = 1'b0;
    else if (msi_state_q[1][cpu_idx] == MSI_I) victim_way = 1'b1;
    else                                       victim_way = lru_q[cpu_idx];
  end

  // Merge helper for installing a cache line + pending store
  logic [LINE_BITS-1:0] merged_fill_line;
  always_comb begin
    merged_fill_line = d2d_rsp_data;
    if (cpu_we_q) begin
      for (int b = 0; b < 4; b++) begin
        if (cpu_be_q[b]) begin
          merged_fill_line[(cpu_word_off*32) + (b*8) +: 8] = cpu_wdata_q[b*8 +: 8];
        end
      end
    end
  end

  // Store-hit byte-enable line mapping
  logic [LINE_B-1:0]    cpu_store_line_be;
  logic [LINE_BITS-1:0] cpu_store_line_data;
  always_comb begin
    cpu_store_line_be   = '0;
    cpu_store_line_data = '0;
    cpu_store_line_be[cpu_word_off*4 +: 4]     = cpu_be_q;
    cpu_store_line_data[cpu_word_off*32 +: 32] = cpu_wdata_q;
  end

  // Channel accept conditions (FWD always allowed outside active lookup/send)
  logic can_accept_fwd;
  assign can_accept_fwd = (state_q == LD_IDLE) || (state_q == LD_WB_REQ) ||
                          (state_q == LD_WB_WAIT) || (state_q == LD_MISS_REQ) ||
                          (state_q == LD_MISS_WAIT) || (state_q == LD_PUTS_REQ) ||
                          (state_q == LD_PUTS_WAIT);

  assign d2d_fwd_ready = can_accept_fwd;
  assign cpu_req_ready = (state_q == LD_IDLE) && !d2d_fwd_valid;

  assign d2d_prsp_valid = (state_q == LD_FWD_SEND);
  assign d2d_prsp_cmd   = prsp_cmd_q;
  assign d2d_prsp_addr  = prsp_addr_q;
  assign d2d_prsp_data  = prsp_data_q;

  // D2D REQ outputs (driven solely from registered decoupled buffer)
  assign d2d_req_valid = req_buf_vld_q;
  assign d2d_req_cmd   = req_buf_cmd_q;
  assign d2d_req_addr  = req_buf_addr_q;
  assign d2d_req_data  = req_buf_data_q;

  // D2D RSP ready (do not consume if servicing a FWD probe on this cycle)
  assign d2d_rsp_ready = !d2d_fwd_valid &&
                         ((state_q == LD_WB_WAIT) || (state_q == LD_MISS_WAIT) ||
                          (state_q == LD_PUTS_WAIT));

  // SRAM drive mux
  always_comb begin
    tag_en     = '0;
    tag_we     = '0;
    tag_addr   = cpu_idx;
    tag_wdata  = cpu_tag;
    data_en    = '0;
    data_we    = '0;
    data_be    = {LINE_B{1'b1}};
    data_addr  = cpu_idx;
    data_wdata = merged_fill_line;

    if (can_accept_fwd && d2d_fwd_valid) begin
      tag_en    = 2'b11;
      tag_addr  = d2d_fwd_addr[IDX_W-1:0];
      data_en   = 2'b11;
      data_addr = d2d_fwd_addr[IDX_W-1:0];
    end else if (state_q == LD_IDLE && cpu_req_valid) begin
      tag_en    = 2'b11;
      tag_addr  = cpu_req_addr[OFF_W +: IDX_W];
      data_en   = 2'b11;
      data_addr = cpu_req_addr[OFF_W +: IDX_W];
    end else if (state_q == LD_CPU_LOOKUP) begin
      if (cpu_we_q && cpu_hit && (msi_state_q[cpu_hit_way][cpu_idx] == MSI_M)) begin
        data_en[cpu_hit_way] = 1'b1;
        data_we[cpu_hit_way] = 1'b1;
        data_be              = cpu_store_line_be;
        data_addr            = cpu_idx;
        data_wdata           = cpu_store_line_data;
      end
    end else if (state_q == LD_MISS_WAIT && d2d_rsp_valid && !d2d_fwd_valid) begin
      tag_en[target_way_q]  = 1'b1;
      tag_we[target_way_q]  = 1'b1;
      tag_addr              = cpu_idx;
      tag_wdata             = cpu_tag;
      data_en[target_way_q] = 1'b1;
      data_we[target_way_q] = 1'b1;
      data_be               = {LINE_B{1'b1}};
      data_addr             = cpu_idx;
      data_wdata            = merged_fill_line;
    end
  end

  // Main FSM
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state_q       <= LD_IDLE;
      saved_state_q <= LD_IDLE;
      cpu_we_q      <= 1'b0;
      cpu_addr_q    <= 32'd0;
      cpu_wdata_q   <= 32'd0;
      cpu_be_q      <= 4'd0;
      target_way_q  <= 1'b0;
      wb_pending_q  <= 1'b0;
      wb_addr_q     <= '0;
      wb_data_q     <= '0;
      puts_addr_q   <= '0;
      fwd_cmd_q     <= 2'd0;
      fwd_addr_q    <= '0;
      prsp_cmd_q     <= 2'd0;
      prsp_addr_q    <= '0;
      prsp_data_q    <= '0;
      req_buf_vld_q  <= 1'b0;
      req_buf_cmd_q  <= 3'd0;
      req_buf_addr_q <= '0;
      req_buf_data_q <= '0;
      cpu_rsp_valid <= 1'b0;
      cpu_rsp_rdata <= 32'd0;
      perf_hit_o    <= 1'b0;
      perf_miss_o   <= 1'b0;
      perf_wb_o     <= 1'b0;
      for (int s = 0; s < SETS; s++) begin
        lru_q[s] <= 1'b0;
        for (int w = 0; w < WAYS; w++) begin
          msi_state_q[w][s] <= MSI_I;
        end
      end
    end else begin
      cpu_rsp_valid <= 1'b0;
      perf_hit_o    <= 1'b0;
      perf_miss_o   <= 1'b0;
      perf_wb_o     <= 1'b0;

      // Drain decoupled REQ buffer whenever downstream accepts (even during FWD!)
      if (req_buf_vld_q && d2d_req_ready) begin
        req_buf_vld_q <= 1'b0;
      end

      // Priority 1: Handle FWD probe whenever allowed
      if (can_accept_fwd && d2d_fwd_valid) begin
        saved_state_q <= state_q;
        fwd_cmd_q     <= d2d_fwd_cmd;
        fwd_addr_q    <= d2d_fwd_addr;
        state_q       <= LD_FWD_LOOKUP;
      end else begin
        case (state_q)
          LD_IDLE: begin
            if (cpu_req_valid) begin
              cpu_we_q    <= cpu_req_we;
              cpu_addr_q  <= cpu_req_addr;
              cpu_wdata_q <= cpu_req_wdata;
              cpu_be_q    <= cpu_req_be;
              state_q     <= LD_CPU_LOOKUP;
            end
          end

          LD_CPU_LOOKUP: begin
            if (!cpu_we_q && cpu_hit) begin
              // Read hit (S or M)
              cpu_rsp_valid  <= 1'b1;
              cpu_rsp_rdata  <= data_rdata[cpu_hit_way][cpu_word_off*32 +: 32];
              lru_q[cpu_idx] <= ~cpu_hit_way;
              perf_hit_o     <= 1'b1;
              state_q        <= LD_IDLE;
            end else if (cpu_we_q && cpu_hit && (msi_state_q[cpu_hit_way][cpu_idx] == MSI_M)) begin
              // Write hit in M
              cpu_rsp_valid  <= 1'b1;
              cpu_rsp_rdata  <= 32'd0;
              lru_q[cpu_idx] <= ~cpu_hit_way;
              perf_hit_o     <= 1'b1;
              state_q        <= LD_IDLE;
            end else if (cpu_we_q && cpu_hit && (msi_state_q[cpu_hit_way][cpu_idx] == MSI_S)) begin
              // Upgrade miss: S -> M (no eviction)
              target_way_q <= cpu_hit_way;
              perf_miss_o  <= 1'b1;
              state_q      <= LD_MISS_REQ;
            end else begin
              // Read or Write miss: allocate victim way
              target_way_q <= victim_way;
              perf_miss_o  <= 1'b1;
              if (msi_state_q[victim_way][cpu_idx] == MSI_M) begin
                wb_pending_q                      <= 1'b1;
                wb_addr_q                         <= {tag_rdata[victim_way], cpu_idx};
                wb_data_q                         <= data_rdata[victim_way];
                msi_state_q[victim_way][cpu_idx]  <= MSI_I;
                perf_wb_o                         <= 1'b1;
                state_q                           <= LD_WB_REQ;
              end else if (msi_state_q[victim_way][cpu_idx] == MSI_S) begin
                puts_addr_q                       <= {tag_rdata[victim_way], cpu_idx};
                msi_state_q[victim_way][cpu_idx]  <= MSI_I;
                state_q                           <= LD_PUTS_REQ;
              end else begin
                state_q <= LD_MISS_REQ;
              end
            end
          end

          LD_WB_REQ: begin
            if (!req_buf_vld_q) begin
              req_buf_vld_q  <= 1'b1;
              req_buf_cmd_q  <= REQ_PUTM;
              req_buf_addr_q <= wb_addr_q;
              req_buf_data_q <= wb_data_q;
              state_q        <= LD_WB_WAIT;
            end
          end

          LD_WB_WAIT: begin
            if (d2d_rsp_valid && (d2d_rsp_cmd == RSP_PUT_ACK)) begin
              wb_pending_q <= 1'b0;
              state_q      <= LD_MISS_REQ;
            end
          end

          LD_PUTS_REQ: begin
            if (!req_buf_vld_q) begin
              req_buf_vld_q  <= 1'b1;
              req_buf_cmd_q  <= REQ_PUTS;
              req_buf_addr_q <= puts_addr_q;
              req_buf_data_q <= '0;
              state_q        <= LD_PUTS_WAIT;
            end
          end

          LD_PUTS_WAIT: begin
            if (d2d_rsp_valid && (d2d_rsp_cmd == RSP_PUT_ACK)) begin
              state_q <= LD_MISS_REQ;
            end
          end

          LD_MISS_REQ: begin
            if (!req_buf_vld_q) begin
              req_buf_vld_q  <= 1'b1;
              req_buf_cmd_q  <= cpu_we_q ? REQ_GETM : REQ_GETS;
              req_buf_addr_q <= cpu_line_addr;
              req_buf_data_q <= '0;
              state_q        <= LD_MISS_WAIT;
            end
          end

          LD_MISS_WAIT: begin
            if (d2d_rsp_valid && (d2d_rsp_cmd == RSP_DATA_S || d2d_rsp_cmd == RSP_DATA_M)) begin
              if (cpu_we_q) begin
                msi_state_q[target_way_q][cpu_idx] <= MSI_M;
                cpu_rsp_rdata                      <= 32'd0;
              end else begin
                msi_state_q[target_way_q][cpu_idx] <= (d2d_rsp_cmd == RSP_DATA_M) ? MSI_M : MSI_S;
                cpu_rsp_rdata                      <= d2d_rsp_data[cpu_word_off*32 +: 32];
              end
              lru_q[cpu_idx] <= ~target_way_q;
              cpu_rsp_valid  <= 1'b1;
              state_q        <= LD_IDLE;
            end
          end

          LD_FWD_LOOKUP: begin
            prsp_addr_q <= fwd_addr_q;
            if (wb_pending_q && (fwd_addr_q == wb_addr_q)) begin
              // Writeback race: L2 asked for dirty line currently in our WB buffer
              prsp_cmd_q  <= PRSP_DATA_WB;
              prsp_data_q <= wb_data_q;
            end else if (fwd_hit) begin
              case (fwd_cmd_q)
                FWD_INV: begin
                  msi_state_q[fwd_hit_way][fwd_idx] <= MSI_I;
                  prsp_cmd_q                        <= PRSP_INV_ACK;
                  prsp_data_q                       <= '0;
                end
                FWD_DOWNGRADE: begin
                  if (msi_state_q[fwd_hit_way][fwd_idx] == MSI_M) begin
                    msi_state_q[fwd_hit_way][fwd_idx] <= MSI_S;
                    prsp_cmd_q                        <= PRSP_DATA_WB;
                    prsp_data_q                       <= data_rdata[fwd_hit_way];
                  end else begin
                    prsp_cmd_q  <= PRSP_INV_ACK;
                    prsp_data_q <= '0;
                  end
                end
                FWD_FLUSH_INV: begin
                  if (msi_state_q[fwd_hit_way][fwd_idx] == MSI_M) begin
                    msi_state_q[fwd_hit_way][fwd_idx] <= MSI_I;
                    prsp_cmd_q                        <= PRSP_DATA_WB;
                    prsp_data_q                       <= data_rdata[fwd_hit_way];
                  end else begin
                    msi_state_q[fwd_hit_way][fwd_idx] <= MSI_I;
                    prsp_cmd_q                        <= PRSP_INV_ACK;
                    prsp_data_q                       <= '0;
                  end
                end
                default: begin
                  prsp_cmd_q  <= PRSP_INV_ACK;
                  prsp_data_q <= '0;
                end
              endcase
            end else begin
              // Already evicted / not present
              prsp_cmd_q  <= PRSP_INV_ACK;
              prsp_data_q <= '0;
            end
            state_q <= LD_FWD_SEND;
          end

          LD_FWD_SEND: begin
            if (d2d_prsp_ready) begin
              state_q <= saved_state_q;
            end
          end

          default: state_q <= LD_IDLE;
        endcase
      end
    end
  end

endmodule
