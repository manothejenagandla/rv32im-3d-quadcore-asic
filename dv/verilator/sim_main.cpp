// ============================================================================
// File: sim_main.cpp
// Project: rv32im_3d_quadcore
// Description: Verilator C++ DV harness with:
//                - Inline RV32IM assembler (no external cross-compiler needed)
//                - Parameterized-latency external DRAM model (128-bit line bus)
//                - Lockstep golden C++ ISS commit checker (Core 0)
//                - 7 directed + multicore MSI coherence + random stress tests
//                - Functional & cache performance coverage summary
//                - Optional VCD waveform dump (+vcd)
// ============================================================================

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <iostream>
#include <random>
#include <string>
#include <vector>

#include "verilated.h"
#include "verilated_vcd_c.h"
#include "Vtb_top.h"
#include "rv32im_iss.hpp"

// ----------------------------------------------------------------------------
// Inline RV32IM Instruction Encoders
// ----------------------------------------------------------------------------
static inline uint32_t enc_r(uint32_t f7, uint32_t rs2, uint32_t rs1, uint32_t f3, uint32_t rd, uint32_t opc = 0x33) {
  return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | opc;
}
static inline uint32_t enc_i(int32_t imm, uint32_t rs1, uint32_t f3, uint32_t rd, uint32_t opc) {
  return ((uint32_t(imm) & 0xFFFu) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | opc;
}
static inline uint32_t enc_s(int32_t imm, uint32_t rs2, uint32_t rs1, uint32_t f3) {
  uint32_t u = uint32_t(imm);
  return (((u >> 5) & 0x7Fu) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((u & 0x1Fu) << 7) | 0x23u;
}
static inline uint32_t enc_b(int32_t imm, uint32_t rs2, uint32_t rs1, uint32_t f3) {
  uint32_t u = uint32_t(imm);
  return (((u >> 12) & 1u) << 31) | (((u >> 5) & 0x3Fu) << 25) | (rs2 << 20) | (rs1 << 15) |
         (f3 << 12) | (((u >> 1) & 0xFu) << 8) | (((u >> 11) & 1u) << 7) | 0x63u;
}
static inline uint32_t enc_u(uint32_t imm, uint32_t rd, uint32_t opc) {
  return (imm & 0xFFFFF000u) | (rd << 7) | opc;
}
static inline uint32_t enc_j(int32_t imm, uint32_t rd) {
  uint32_t u = uint32_t(imm);
  return (((u >> 20) & 1u) << 31) | (((u >> 1) & 0x3FFu) << 21) | (((u >> 11) & 1u) << 20) |
         (((u >> 12) & 0xFFu) << 12) | (rd << 7) | 0x6Fu;
}

// Convenience mnemonics
static inline uint32_t NOP() { return enc_i(0, 0, 0, 0, 0x13); }
static inline uint32_t ADDI(int rd, int rs1, int imm) { return enc_i(imm, rs1, 0, rd, 0x13); }
static inline uint32_t SLTI(int rd, int rs1, int imm) { return enc_i(imm, rs1, 2, rd, 0x13); }
static inline uint32_t SLTIU(int rd, int rs1, int imm) { return enc_i(imm, rs1, 3, rd, 0x13); }
static inline uint32_t XORI(int rd, int rs1, int imm) { return enc_i(imm, rs1, 4, rd, 0x13); }
static inline uint32_t ORI(int rd, int rs1, int imm) { return enc_i(imm, rs1, 6, rd, 0x13); }
static inline uint32_t ANDI(int rd, int rs1, int imm) { return enc_i(imm, rs1, 7, rd, 0x13); }
static inline uint32_t SLLI(int rd, int rs1, int sh) { return enc_r(0x00, sh, rs1, 1, rd, 0x13); }
static inline uint32_t SRLI(int rd, int rs1, int sh) { return enc_r(0x00, sh, rs1, 5, rd, 0x13); }
static inline uint32_t SRAI(int rd, int rs1, int sh) { return enc_r(0x20, sh, rs1, 5, rd, 0x13); }
static inline uint32_t ADD(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 0, rd); }
static inline uint32_t SUB(int rd, int r1, int r2) { return enc_r(0x20, r2, r1, 0, rd); }
static inline uint32_t SLL(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 1, rd); }
static inline uint32_t SLT(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 2, rd); }
static inline uint32_t SLTU(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 3, rd); }
static inline uint32_t XOR(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 4, rd); }
static inline uint32_t SRL(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 5, rd); }
static inline uint32_t SRA(int rd, int r1, int r2) { return enc_r(0x20, r2, r1, 5, rd); }
static inline uint32_t OR(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 6, rd); }
static inline uint32_t AND(int rd, int r1, int r2) { return enc_r(0x00, r2, r1, 7, rd); }
static inline uint32_t MUL(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 0, rd); }
static inline uint32_t MULH(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 1, rd); }
static inline uint32_t MULHSU(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 2, rd); }
static inline uint32_t MULHU(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 3, rd); }
static inline uint32_t DIV(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 4, rd); }
static inline uint32_t DIVU(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 5, rd); }
static inline uint32_t REM(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 6, rd); }
static inline uint32_t REMU(int rd, int r1, int r2) { return enc_r(0x01, r2, r1, 7, rd); }
static inline uint32_t LUI(int rd, uint32_t imm20) { return enc_u(imm20 << 12, rd, 0x37); }
static inline uint32_t AUIPC(int rd, uint32_t imm20) { return enc_u(imm20 << 12, rd, 0x17); }
static inline uint32_t JAL(int rd, int imm) { return enc_j(imm, rd); }
static inline uint32_t JALR(int rd, int rs1, int imm) { return enc_i(imm, rs1, 0, rd, 0x67); }
static inline uint32_t BEQ(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 0); }
static inline uint32_t BNE(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 1); }
static inline uint32_t BLT(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 4); }
static inline uint32_t BGE(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 5); }
static inline uint32_t BLTU(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 6); }
static inline uint32_t BGEU(int r1, int r2, int imm) { return enc_b(imm, r2, r1, 7); }
static inline uint32_t LB(int rd, int r1, int imm) { return enc_i(imm, r1, 0, rd, 0x03); }
static inline uint32_t LH(int rd, int r1, int imm) { return enc_i(imm, r1, 1, rd, 0x03); }
static inline uint32_t LW(int rd, int r1, int imm) { return enc_i(imm, r1, 2, rd, 0x03); }
static inline uint32_t LBU(int rd, int r1, int imm) { return enc_i(imm, r1, 4, rd, 0x03); }
static inline uint32_t LHU(int rd, int r1, int imm) { return enc_i(imm, r1, 5, rd, 0x03); }
static inline uint32_t SB(int r2, int r1, int imm) { return enc_s(imm, r2, r1, 0); }
static inline uint32_t SH(int r2, int r1, int imm) { return enc_s(imm, r2, r1, 1); }
static inline uint32_t SW(int r2, int r1, int imm) { return enc_s(imm, r2, r1, 2); }
static inline uint32_t FENCE() { return 0x0FF0000Fu; }
static inline uint32_t FENCE_I() { return 0x0000100Fu; }
static inline uint32_t ECALL() { return 0x00000073u; }
static inline uint32_t MRET() { return 0x30200073u; }
static inline uint32_t CSRRW(int rd, int csr, int rs1) { return enc_i(csr, rs1, 1, rd, 0x73); }
static inline uint32_t CSRRS(int rd, int csr, int rs1) { return enc_i(csr, rs1, 2, rd, 0x73); }
static inline uint32_t CSRRC(int rd, int csr, int rs1) { return enc_i(csr, rs1, 3, rd, 0x73); }
static inline uint32_t CSRRWI(int rd, int csr, int uimm) { return enc_i(csr, uimm, 5, rd, 0x73); }

static void emit_li(std::vector<uint32_t>& p, int rd, uint32_t val) {
  int32_t lo = int32_t(val << 20) >> 20;
  uint32_t hi = (val - uint32_t(lo)) >> 12;
  if (hi == 0) {
    p.push_back(ADDI(rd, 0, lo));
  } else {
    p.push_back(LUI(rd, hi));
    if (lo != 0) p.push_back(ADDI(rd, rd, lo));
  }
}

// ----------------------------------------------------------------------------
// Simulation Environment + DRAM + MMIO + Coverage
// ----------------------------------------------------------------------------
struct CoverageStats {
  uint64_t retired[4]{};
  uint64_t l1d_hit[4]{}, l1d_miss[4]{}, l1d_wb[4]{};
  uint64_t l2_hit = 0, l2_miss = 0, l2_evict = 0;
  uint64_t opc_seen[128]{};
};

class SimHarness {
public:
  Vtb_top* dut = nullptr;
  VerilatedVcdC* vcd = nullptr;
  uint64_t tick_count = 0;
  static constexpr size_t DRAM_BYTES = 512 * 1024;
  std::vector<uint8_t> dram;
  uint32_t mmio_regs[4]{};
  std::mt19937 rng{0x12345678u};
  int min_dram_lat = 1;
  int max_dram_lat = 1;
  CoverageStats cov{};

  // DRAM request queue (1 outstanding from blocking L2)
  bool     dram_busy = false;
  bool     dram_we   = false;
  uint32_t dram_addr = 0;
  uint32_t dram_wd[4]{};
  int      dram_cnt  = 0;

  explicit SimHarness(bool enable_vcd) : dram(DRAM_BYTES, 0) {
    dut = new Vtb_top;
    if (enable_vcd) {
      Verilated::traceEverOn(true);
      vcd = new VerilatedVcdC;
      dut->trace(vcd, 99);
      vcd->open("wave.vcd");
    }
  }

  ~SimHarness() {
    if (vcd) { vcd->close(); delete vcd; }
    delete dut;
  }

  void clear_mem() {
    std::fill(dram.begin(), dram.end(), 0);
    std::memset(mmio_regs, 0, sizeof(mmio_regs));
    dram_busy = false;
    dram_cnt  = 0;
  }

  void write_u32(uint32_t addr, uint32_t val) {
    if (addr + 3 >= dram.size()) return;
    dram[addr]     = val & 0xFF;
    dram[addr + 1] = (val >> 8) & 0xFF;
    dram[addr + 2] = (val >> 16) & 0xFF;
    dram[addr + 3] = (val >> 24) & 0xFF;
  }

  uint32_t read_u32(uint32_t addr) const {
    if (addr + 3 >= dram.size()) return 0;
    return uint32_t(dram[addr]) |
           (uint32_t(dram[addr + 1]) << 8) |
           (uint32_t(dram[addr + 2]) << 16) |
           (uint32_t(dram[addr + 3]) << 24);
  }

  void load_program(uint32_t base, const std::vector<uint32_t>& prog) {
    for (size_t i = 0; i < prog.size(); ++i) {
      write_u32(base + uint32_t(i * 4), prog[i]);
    }
  }

  void step_cycle() {
    // 1. Setup DRAM & MMIO inputs BEFORE rising clock edge (clk == 0)
    bool sending_rsp = (dram_busy && dram_cnt == 0);
    dut->mem_req_ready  = dram_busy ? 0 : 1;
    dut->mem_rsp_valid  = sending_rsp ? 1 : 0;
    if (sending_rsp) {
      if (dram_we) {
        for (int w = 0; w < 4; ++w) write_u32(dram_addr + w * 4, dram_wd[w]);
      } else {
        for (int w = 0; w < 4; ++w) dut->mem_rsp_rdata[w] = read_u32(dram_addr + w * 4);
      }
    }

    // Settle combinational outputs for current state (clk == 0)
    dut->eval();

    // Handle MMIO requests (1-cycle combinational ack sampled on posedge)
    uint32_t mmio_v = dut->mmio_req_valid;
    uint32_t mmio_w = dut->mmio_req_we;
    uint32_t m_addr[4]  = {dut->mmio_req_addr0, dut->mmio_req_addr1, dut->mmio_req_addr2, dut->mmio_req_addr3};
    uint32_t m_wdata[4] = {dut->mmio_req_wdata0, dut->mmio_req_wdata1, dut->mmio_req_wdata2, dut->mmio_req_wdata3};
    uint32_t m_rsp_v = 0;
    uint32_t m_rdata[4]{};
    for (int c = 0; c < 4; ++c) {
      if (mmio_v & (1u << c)) {
        uint32_t idx = (m_addr[c] >> 2) & 3u;
        if (mmio_w & (1u << c)) mmio_regs[idx] = m_wdata[c];
        m_rdata[c] = mmio_regs[idx];
        m_rsp_v |= (1u << c);
      }
    }
    dut->mmio_rsp_valid  = m_rsp_v;
    dut->mmio_rsp_rdata0 = m_rdata[0];
    dut->mmio_rsp_rdata1 = m_rdata[1];
    dut->mmio_rsp_rdata2 = m_rdata[2];
    dut->mmio_rsp_rdata3 = m_rdata[3];

    // Capture DRAM request handshake BEFORE posedge updates DUT FSM
    bool req_fire = (dut->mem_req_valid && dut->mem_req_ready);
    bool req_we   = dut->mem_req_we;
    uint32_t req_addr = dut->mem_req_addr << 4;
    uint32_t req_wd[4]{};
    if (req_fire) {
      for (int w = 0; w < 4; ++w) req_wd[w] = dut->mem_req_wdata[w];
    }

    // 2. Rising edge: clk 0 -> 1
    dut->clk = 1;
    dut->eval();
    if (vcd) vcd->dump(tick_count * 10 + 5);

    // Advance DRAM state machine based on pre-edge handshake
    if (sending_rsp) {
      dram_busy = false;
    }
    if (req_fire) {
      dram_busy = true;
      dram_we   = req_we;
      dram_addr = req_addr;
      for (int w = 0; w < 4; ++w) dram_wd[w] = req_wd[w];
      std::uniform_int_distribution<int> dist(min_dram_lat, max_dram_lat);
      dram_cnt = dist(rng);
    } else if (dram_busy && dram_cnt > 0) {
      dram_cnt--;
    }

    // Collect registered perf & coverage stats (post-edge)
    for (int c = 0; c < 4; ++c) {
      if (dut->rvfi_valid & (1u << c)) cov.retired[c]++;
      if (dut->perf_l1d_hit_o & (1u << c)) cov.l1d_hit[c]++;
      if (dut->perf_l1d_miss_o & (1u << c)) cov.l1d_miss[c]++;
      if (dut->perf_l1d_wb_o & (1u << c)) cov.l1d_wb[c]++;
    }
    if (dut->rvfi_valid & 1u) cov.opc_seen[dut->rvfi_insn0 & 0x7F]++;
    if (dut->perf_l2_hit_o) cov.l2_hit++;
    if (dut->perf_l2_miss_o) cov.l2_miss++;
    if (dut->perf_l2_evict_o) cov.l2_evict++;

    // 3. Falling edge: clk 1 -> 0
    dut->clk = 0;
    dut->eval();
    if (vcd) vcd->dump(tick_count * 10 + 10);
    tick_count++;
  }

  void reset(uint32_t boot_addr = 0x0) {
    dut->rst_n     = 0;
    dut->boot_addr = boot_addr;
    dut->clk       = 0;
    dram_busy      = false;
    dram_cnt       = 0;
    for (int i = 0; i < 8; ++i) step_cycle();
    dut->rst_n = 1;
  }

  bool run_lockstep_core0(const std::string& name, const std::vector<uint32_t>& prog,
                          uint32_t max_cycles = 20000) {
    clear_mem();
    load_program(0x0, prog);
    Rv32imIss iss(0, DRAM_BYTES);
    iss.reset(0x0);
    std::memcpy(iss.mem.data(), dram.data(), DRAM_BYTES);

    reset(0x0);
    uint32_t checks = 0;
    for (uint32_t cyc = 0; cyc < max_cycles; ++cyc) {
      step_cycle();
      if (dut->rvfi_valid & 1u) {
        IssCommit exp = iss.step();
        if (dut->rvfi_pc0 != exp.pc || dut->rvfi_insn0 != exp.insn) {
          std::printf("[FAIL] %s: PC/INSN mismatch! RTL pc=0x%08x insn=0x%08x | ISS pc=0x%08x insn=0x%08x\n",
                      name.c_str(), dut->rvfi_pc0, dut->rvfi_insn0, exp.pc, exp.insn);
          return false;
        }
        bool rtl_we = (dut->rvfi_rd_we & 1u) != 0;
        if (rtl_we != exp.rd_we ||
            (rtl_we && (dut->rvfi_rd_addr0 != exp.rd_addr || dut->rvfi_rd_wdata0 != exp.rd_wdata))) {
          std::printf("[FAIL] %s: WB mismatch at pc=0x%08x! RTL we=%d rd=%u val=0x%08x | ISS we=%d rd=%u val=0x%08x\n",
                      name.c_str(), exp.pc, int(rtl_we), dut->rvfi_rd_addr0, dut->rvfi_rd_wdata0,
                      int(exp.rd_we), exp.rd_addr, exp.rd_wdata);
          return false;
        }
        checks++;
      }
      if (dut->halted_o & 1u) {
        if (dut->sva_error_count != 0) {
          std::printf("[FAIL] %s: SVA errors = %d\n", name.c_str(), dut->sva_error_count);
          return false;
        }
        std::printf("[PASS] %-30s (lockstep %u insns, %u cycles, sva_err=0)\n",
                    name.c_str(), checks, cyc + 1);
        return true;
      }
    }
    std::printf("[FAIL] %s: TIMEOUT after %u cycles (halted=0x%x, retired=%u, last_pc=0x%08x, last_insn=0x%08x, sva=%d)\n",
                name.c_str(), max_cycles, dut->halted_o, checks, dut->rvfi_pc0, dut->rvfi_insn0, dut->sva_error_count);
    return false;
  }

  bool run_multicore(const std::string& name, const std::vector<uint32_t>& prog,
                     const std::function<bool(const SimHarness&)>& check,
                     uint32_t max_cycles = 100000) {
    load_program(0x0, prog);
    reset(0x0);
    for (uint32_t cyc = 0; cyc < max_cycles; ++cyc) {
      step_cycle();
      if ((dut->halted_o & 0xF) == 0xF) {
        // Wait a few cycles for any trailing writebacks
        for (int k = 0; k < 20; ++k) step_cycle();
        if (dut->sva_error_count != 0) {
          std::printf("[FAIL] %s: SVA errors = %d\n", name.c_str(), dut->sva_error_count);
          return false;
        }
        if (!check(*this)) {
          std::printf("[FAIL] %s: result check failed at %u cycles\n", name.c_str(), cyc + 1);
          return false;
        }
        std::printf("[PASS] %-30s (4 cores halted, %u cycles, sva_err=0)\n", name.c_str(), cyc + 1);
        return true;
      }
    }
    std::printf("[FAIL] %s: TIMEOUT after %u cycles (halted=0x%x, sva=%d)\n",
                name.c_str(), max_cycles, dut->halted_o, dut->sva_error_count);
    return false;
  }
};

// ----------------------------------------------------------------------------
// Test Suite (7 Comprehensive Tests)
// ----------------------------------------------------------------------------
int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  bool enable_vcd = false;
  for (int i = 1; i < argc; ++i) {
    if (std::string(argv[i]) == "+vcd") enable_vcd = true;
  }

  SimHarness sim(enable_vcd);
  int passed = 0, total = 0;

  // Test 1: RV32I ALU & Pipeline Hazards (Lockstep ISS)
  {
    total++;
    std::vector<uint32_t> p;
    p.push_back(ADDI(1, 0, 15));
    p.push_back(ADDI(2, 0, -7));
    p.push_back(ADD(3, 1, 2));        // EX->EX forward
    p.push_back(SUB(4, 3, 2));        // EX->EX forward
    p.push_back(XOR(5, 1, 2));
    p.push_back(OR(6, 1, 2));
    p.push_back(AND(7, 1, 2));
    p.push_back(SLT(8, 2, 1));        // -7 < 15 => 1
    p.push_back(SLTU(9, 2, 1));       // 0xFFFFFFF9 < 15 => 0
    p.push_back(SLLI(10, 1, 4));
    p.push_back(SRLI(11, 2, 4));
    p.push_back(SRAI(12, 2, 2));
    p.push_back(SLL(13, 1, 4));
    p.push_back(SRL(14, 2, 1));
    p.push_back(SRA(15, 2, 1));
    p.push_back(ADDI(0, 1, 123));     // x0 must remain 0
    p.push_back(ADD(16, 0, 3));
    p.push_back(LUI(17, 0x12345));
    p.push_back(AUIPC(18, 0x1));
    p.push_back(SLTI(19, 2, 0));
    p.push_back(SLTIU(20, 1, 20));
    p.push_back(XORI(21, 1, 0xFF));
    p.push_back(ORI(22, 1, 0xF0));
    p.push_back(ANDI(23, 1, 0x05));
    p.push_back(SW(17, 0, 0x1000));
    p.push_back(LW(24, 0, 0x1000));
    p.push_back(ADD(25, 24, 1));      // Load-use hazard
    p.push_back(ECALL());
    if (sim.run_lockstep_core0("rv32i_alu_hazards", p)) passed++;
  }

  // Test 2: Branches, Jumps & Sub-Word Loads/Stores (Lockstep ISS)
  {
    total++;
    std::vector<uint32_t> p;
    p.push_back(ADDI(1, 0, 0x100));   // base = 0x1000 after shift
    p.push_back(SLLI(1, 1, 4));
    emit_li(p, 2, 0xDEADBEEFu);
    p.push_back(SW(2, 1, 0));
    p.push_back(LB(3, 1, 0));
    p.push_back(LBU(4, 1, 0));
    p.push_back(LH(5, 1, 2));
    p.push_back(LHU(6, 1, 2));
    p.push_back(SB(3, 1, 5));
    p.push_back(SH(5, 1, 6));
    p.push_back(LW(7, 1, 4));
    // Branch checks
    p.push_back(ADDI(8, 0, 5));
    p.push_back(ADDI(9, 0, -5));
    p.push_back(BEQ(8, 8, 8));        // taken -> skip next
    p.push_back(ADDI(10, 0, 1));
    p.push_back(BNE(8, 9, 8));        // taken
    p.push_back(ADDI(10, 0, 2));
    p.push_back(BLT(9, 8, 8));        // taken
    p.push_back(ADDI(10, 0, 3));
    p.push_back(BGE(8, 9, 8));        // taken
    p.push_back(ADDI(10, 0, 4));
    p.push_back(BLTU(8, 9, 8));       // taken (5 < 0xFFFFFFFB)
    p.push_back(ADDI(10, 0, 5));
    p.push_back(BGEU(9, 8, 8));       // taken
    p.push_back(ADDI(10, 0, 6));
    p.push_back(JAL(11, 8));          // taken -> skip next
    p.push_back(ADDI(10, 0, 7));
    p.push_back(AUIPC(12, 0));
    p.push_back(JALR(13, 12, 12));    // jump over ADDI
    p.push_back(ADDI(10, 0, 8));
    p.push_back(ECALL());
    if (sim.run_lockstep_core0("rv32i_branches_loads_stores", p)) passed++;
  }

  // Test 3: RV32M Mul/Div Corner Cases (Lockstep ISS)
  {
    total++;
    std::vector<uint32_t> p;
    emit_li(p, 1, 0x80000000u);       // INT32_MIN
    emit_li(p, 2, 0xFFFFFFFFu);       // -1
    emit_li(p, 3, 0x12345678u);
    emit_li(p, 4, 0x00000007u);
    p.push_back(MUL(5, 3, 4));
    p.push_back(MULH(6, 1, 2));
    p.push_back(MULH(7, 1, 1));
    p.push_back(MULHSU(8, 1, 2));
    p.push_back(MULHU(9, 2, 2));
    p.push_back(DIV(10, 1, 2));       // overflow -> 0x80000000
    p.push_back(REM(11, 1, 2));       // overflow -> 0
    p.push_back(DIV(12, 3, 0));       // div by 0 -> 0xFFFFFFFF
    p.push_back(DIVU(13, 3, 0));      // div by 0 -> 0xFFFFFFFF
    p.push_back(REM(14, 3, 0));       // rem by 0 -> x3
    p.push_back(REMU(15, 3, 0));      // rem by 0 -> x3
    p.push_back(ADDI(16, 0, -17));
    p.push_back(ADDI(17, 0, 5));
    p.push_back(DIV(18, 16, 17));     // -3
    p.push_back(REM(19, 16, 17));     // -2
    p.push_back(DIVU(20, 3, 4));
    p.push_back(REMU(21, 3, 4));
    p.push_back(ECALL());
    if (sim.run_lockstep_core0("rv32m_muldiv_corners", p)) passed++;
  }

  // Test 4: mhartid (all 4 cores), ECALL/MRET, FENCE.I self-modifying code
  {
    total++;
    sim.clear_mem();
    std::vector<uint32_t> p;
    // All 4 cores read mhartid and store (0x100 + hartid) to MMIO[hartid]
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = mhartid
    p.push_back(SLLI(2, 1, 2));            // x2 = hartid * 4
    emit_li(p, 3, 0xF0000000u);
    p.push_back(ADD(3, 3, 2));
    p.push_back(ADDI(4, 1, 0x100));
    p.push_back(SW(4, 3, 0));
    // Core 0 also tests self-modifying code + FENCE.I
    p.push_back(BNE(1, 0, 0));             // patched below -> skip to ECALL
    size_t br_idx = p.size() - 1;
    // Target slot at 0x2000: write ADDI x10, x0, 42; JALR x0, x11, 0
    emit_li(p, 5, 0x2000u);
    emit_li(p, 6, ADDI(10, 0, 42));
    emit_li(p, 7, JALR(0, 11, 0));
    p.push_back(SW(6, 5, 0));
    p.push_back(SW(7, 5, 4));
    p.push_back(FENCE_I());
    p.push_back(JALR(11, 5, 0));
    emit_li(p, 8, 0xF0000000u);            // Report SMC result to MMIO[0]
    p.push_back(SW(10, 8, 0));             // MMIO[0] = 42
    size_t end_idx = p.size();
    p[br_idx] = BNE(1, 0, int((end_idx - br_idx) * 4));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 3;
    if (sim.run_multicore("csr_mhartid_and_fence_i", p, [](const SimHarness& s) {
          if (s.mmio_regs[0] != 42u) return false;
          for (int c = 1; c < 4; ++c) {
            if (s.mmio_regs[c] != uint32_t(0x100 + c)) return false;
          }
          return true;
        })) passed++;
  }

  // Test 5: Cache Capacity / Conflict Evictions + Writebacks (Core 0 solo)
  {
    total++;
    std::vector<uint32_t> p;
    // Only Core 0 executes the thrashing loop so other cores don't steal dirty lines
    p.push_back(CSRRS(8, 0xF14, 0));       // x8 = mhartid
    p.push_back(BNE(8, 0, 0));             // patched below -> ECALL
    size_t skip_br = p.size() - 1;
    // Write 16 words spaced by 0x1000 (4 KB stride aliases L1D set 0 -> forces PUTM!)
    emit_li(p, 9, 0x1000u);                // x9 = 0x1000 (does not fit in ADDI imm12!)
    emit_li(p, 1, 0x10000u);
    p.push_back(ADDI(2, 0, 0));
    p.push_back(ADDI(3, 0, 16));
    size_t wloop = p.size();
    p.push_back(ADDI(4, 2, 0x55));
    p.push_back(SW(4, 1, 0));
    p.push_back(ADD(1, 1, 9));             // stride = 4 KB (aliases L1D set 0!)
    p.push_back(ADDI(2, 2, 1));
    p.push_back(BNE(2, 3, int((wloop - p.size()) * 4)));
    // Read back & accumulate
    emit_li(p, 1, 0x10000u);
    p.push_back(ADDI(2, 0, 0));
    p.push_back(ADDI(5, 0, 0));
    size_t rloop = p.size();
    p.push_back(LW(6, 1, 0));
    p.push_back(ADD(5, 5, 6));
    p.push_back(ADD(1, 1, 9));
    p.push_back(ADDI(2, 2, 1));
    p.push_back(BNE(2, 3, int((rloop - p.size()) * 4)));
    emit_li(p, 7, 0x4000u);
    p.push_back(SW(5, 7, 0));
    size_t end_t5 = p.size();
    p[skip_br] = BNE(8, 0, int((end_t5 - skip_br) * 4));
    p.push_back(ECALL());
    sim.clear_mem();
    sim.min_dram_lat = 1; sim.max_dram_lat = 4;
    if (sim.run_lockstep_core0("cache_conflict_evict", p, 40000)) {
      if (sim.cov.l1d_wb[0] > 0) {
        passed++;
      } else {
        std::printf("[FAIL] cache_conflict_evict: expected dirty L1D writebacks (>0), got 0\n");
      }
    }
  }

  // Test 6: Multicore MSI Coherence (False Sharing on SAME 16-byte cache line!)
  {
    total++;
    sim.clear_mem();
    std::vector<uint32_t> p;
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = hartid (0..3)
    p.push_back(SLLI(2, 1, 2));            // offset = hartid * 4 inside line 0x10000!
    emit_li(p, 3, 0x10000u);
    p.push_back(ADD(3, 3, 2));             // addr = 0x10000 + hartid*4 (SAME 16B LINE!)
    p.push_back(ADDI(4, 0, 20));           // 20 increments per core
    size_t loop = p.size();
    p.push_back(LW(5, 3, 0));
    p.push_back(ADDI(5, 5, 1));
    p.push_back(SW(5, 3, 0));
    p.push_back(ADDI(4, 4, -1));
    p.push_back(BNE(4, 0, int((loop - p.size()) * 4)));
    p.push_back(FENCE());
    // Report final coherent word value via uncacheable MMIO[hartid]
    p.push_back(LW(6, 3, 0));
    emit_li(p, 7, 0xF0000000u);
    p.push_back(ADD(7, 7, 2));
    p.push_back(SW(6, 7, 0));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 5;
    if (sim.run_multicore("msi_false_sharing_4core", p, [](const SimHarness& s) {
          for (int c = 0; c < 4; ++c) {
            if (s.mmio_regs[c] != 20u) {
              std::printf("  word[%d] = %u (expected 20)\n", c, s.mmio_regs[c]);
              return false;
            }
          }
          return true;
        }, 120000)) passed++;
  }

  // Test 7: Multicore Producer/Consumer Ring (0 -> 1 -> 2 -> 3)
  {
    total++;
    sim.clear_mem();
    std::vector<uint32_t> p;
    // Shared: payload = 0x11000, flag[0..3] = 0x11010 + hartid*16 (separate lines)
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = hartid
    emit_li(p, 2, 0x11000u);               // payload addr
    emit_li(p, 3, 0x11010u);               // flag base
    p.push_back(BNE(1, 0, 0));             // Core 0 produces first
    size_t b0 = p.size() - 1;
    // Core 0
    emit_li(p, 4, 0xCAFE0001u);
    p.push_back(SW(4, 2, 0));
    p.push_back(FENCE());
    p.push_back(ADDI(5, 0, 1));
    p.push_back(SW(5, 3, 0));              // flag[0] = 1
    p.push_back(ECALL());
    // Cores 1..3 wait on flag[hartid - 1], increment payload, set flag[hartid]
    size_t worker = p.size();
    p[b0] = BNE(1, 0, int((worker - b0) * 4));
    p.push_back(ADDI(6, 1, -1));
    p.push_back(SLLI(6, 6, 4));
    p.push_back(ADD(6, 3, 6));             // &flag[hartid - 1]
    size_t poll = p.size();
    p.push_back(LW(7, 6, 0));
    p.push_back(BEQ(7, 0, int((poll - p.size()) * 4)));
    p.push_back(LW(4, 2, 0));
    p.push_back(ADDI(4, 4, 1));
    p.push_back(SW(4, 2, 0));
    p.push_back(FENCE());
    p.push_back(SLLI(8, 1, 4));
    p.push_back(ADD(8, 3, 8));             // &flag[hartid]
    p.push_back(ADDI(5, 0, 1));
    p.push_back(SW(5, 8, 0));
    // Report final coherent payload via uncacheable MMIO[hartid]
    emit_li(p, 9, 0xF0000000u);
    p.push_back(SLLI(10, 1, 2));
    p.push_back(ADD(9, 9, 10));
    p.push_back(SW(4, 9, 0));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 6;
    if (sim.run_multicore("msi_ring_producer_consumer", p, [](const SimHarness& s) {
          uint32_t v = s.mmio_regs[3];
          if (v != 0xCAFE0004u) std::printf("  payload = 0x%08x (expected 0xCAFE0004)\n", v);
          return v == 0xCAFE0004u;
        }, 120000)) passed++;
  }

  // Test 8: L2 4-Way Capacity Eviction + Back-Invalidation + DRAM Writeback
  {
    total++;
    std::vector<uint32_t> p;
    uint64_t ev_before = sim.cov.l2_evict;
    p.push_back(CSRRS(8, 0xF14, 0));       // x8 = mhartid
    p.push_back(BNE(8, 0, 0));             // solo on Core 0
    size_t skip_br = p.size() - 1;
    // 128 KB 4-way L2 => 32 KB (0x8000) stride aliases ALL lines to L2 set 0!
    // Writing 6 lines forces L2 eviction + L1D back-invalidation + DRAM writeback.
    emit_li(p, 9, 0x8000u);
    emit_li(p, 1, 0x10000u);
    p.push_back(ADDI(2, 0, 0));
    p.push_back(ADDI(3, 0, 6));
    size_t wloop = p.size();
    p.push_back(ADDI(4, 2, 0xA0));
    p.push_back(SW(4, 1, 0));
    p.push_back(ADD(1, 1, 9));
    p.push_back(ADDI(2, 2, 1));
    p.push_back(BNE(2, 3, int((wloop - p.size()) * 4)));
    // Read all 6 lines back (forces evicted dirty lines to refill from DRAM!)
    emit_li(p, 1, 0x10000u);
    p.push_back(ADDI(2, 0, 0));
    p.push_back(ADDI(5, 0, 0));
    size_t rloop = p.size();
    p.push_back(LW(6, 1, 0));
    p.push_back(ADD(5, 5, 6));
    p.push_back(ADD(1, 1, 9));
    p.push_back(ADDI(2, 2, 1));
    p.push_back(BNE(2, 3, int((rloop - p.size()) * 4)));
    size_t end_t8 = p.size();
    p[skip_br] = BNE(8, 0, int((end_t8 - skip_br) * 4));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 5;
    if (sim.run_lockstep_core0("l2_evict_back_inv", p, 60000)) {
      if (sim.cov.l2_evict > ev_before) {
        passed++;
      } else {
        std::printf("[FAIL] l2_evict_back_inv: expected L2 evictions (>0), got 0\n");
      }
    }
  }

  // Test 9: Peterson's Mutual-Exclusion Lock (Cores 0 & 1 over MSI coherence)
  {
    total++;
    sim.clear_mem();
    std::vector<uint32_t> p;
    // Shared lines (separate 16B lines to keep polling clean):
    // flag[0]=0x14000, flag[1]=0x14010, turn=0x14020, counter=0x14030, done[0]=0x14040, done[1]=0x14050
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = hartid
    p.push_back(ADDI(2, 0, 2));
    p.push_back(BGEU(1, 2, 0));            // Cores 2,3 skip to ECALL
    size_t skip_23 = p.size() - 1;
    p.push_back(XORI(3, 1, 1));            // x3 = other = 1 - hartid
    emit_li(p, 4, 0x14000u);               // base
    p.push_back(SLLI(5, 1, 4));
    p.push_back(ADD(5, 4, 5));             // x5 = &flag[me]
    p.push_back(SLLI(6, 3, 4));
    p.push_back(ADD(6, 4, 6));             // x6 = &flag[other]
    p.push_back(ADDI(7, 4, 0x20));         // x7 = &turn
    p.push_back(ADDI(8, 4, 0x30));         // x8 = &counter
    p.push_back(ADDI(9, 0, 15));           // 15 critical sections per core
    size_t outer = p.size();
    p.push_back(ADDI(10, 0, 1));
    p.push_back(SW(10, 5, 0));             // flag[me] = 1
    p.push_back(FENCE());
    p.push_back(SW(3, 7, 0));              // turn = other
    p.push_back(FENCE());
    size_t spin = p.size();
    p.push_back(LW(11, 6, 0));             // flag[other]
    p.push_back(BEQ(11, 0, 12));           // if 0 -> enter CS
    p.push_back(LW(12, 7, 0));             // turn
    p.push_back(BEQ(12, 3, int((spin - p.size()) * 4))); // while turn == other
    // Critical Section
    p.push_back(LW(13, 8, 0));
    p.push_back(ADDI(13, 13, 1));
    p.push_back(SW(13, 8, 0));
    p.push_back(FENCE());
    p.push_back(SW(0, 5, 0));              // flag[me] = 0
    p.push_back(ADDI(9, 9, -1));
    p.push_back(BNE(9, 0, int((outer - p.size()) * 4)));
    // Signal done & wait for other core, then report counter to MMIO[me]
    p.push_back(ADDI(14, 5, 0x40));        // &done[me]
    p.push_back(ADDI(15, 6, 0x40));        // &done[other]
    p.push_back(ADDI(10, 0, 1));
    p.push_back(SW(10, 14, 0));
    p.push_back(FENCE());
    size_t wait_d = p.size();
    p.push_back(LW(11, 15, 0));
    p.push_back(BEQ(11, 0, int((wait_d - p.size()) * 4)));
    p.push_back(LW(13, 8, 0));
    emit_li(p, 16, 0xF0000000u);
    p.push_back(SLLI(17, 1, 2));
    p.push_back(ADD(16, 16, 17));
    p.push_back(SW(13, 16, 0));
    size_t end_t9 = p.size();
    p[skip_23] = BGEU(1, 2, int((end_t9 - skip_23) * 4));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 6;
    if (sim.run_multicore("peterson_lock_2core", p, [](const SimHarness& s) {
          if (s.mmio_regs[0] != 30u || s.mmio_regs[1] != 30u) {
            std::printf("  counter c0=%u c1=%u (expected 30, 30)\n", s.mmio_regs[0], s.mmio_regs[1]);
            return false;
          }
          return true;
        }, 250000)) passed++;
  }

  // Test 10: CSR ECALL / MRET Trap Handling (Lockstep ISS on Core 0)
  {
    total++;
    std::vector<uint32_t> p;
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = mhartid
    p.push_back(BNE(1, 0, 0));             // solo on Core 0
    size_t skip_br = p.size() - 1;
    p.push_back(JAL(0, 0));                // patched -> jump over trap handler
    size_t j_main = p.size() - 1;
    // Trap handler slot:
    size_t handler = p.size();
    p.push_back(CSRRS(10, 0x342, 0));      // x10 = mcause (expect 11)
    p.push_back(CSRRS(11, 0x341, 0));      // x11 = mepc
    p.push_back(ADDI(11, 11, 4));          // advance past ECALL
    p.push_back(CSRRW(0, 0x341, 11));      // mepc = mepc + 4
    p.push_back(MRET());
    // Main:
    size_t main_pc = p.size();
    p[j_main] = JAL(0, int((main_pc - j_main) * 4));
    p.push_back(ADDI(2, 0, int(handler * 4)));
    p.push_back(CSRRW(0, 0x305, 2));       // mtvec = handler
    p.push_back(ADDI(3, 0, 77));
    p.push_back(ECALL());                  // traps to handler -> MRET returns next line!
    p.push_back(ADD(4, 3, 10));            // x4 = 77 + 11 = 88
    p.push_back(CSRRW(0, 0x305, 0));       // mtvec = 0 (next ECALL halts)
    size_t end_t10 = p.size();
    p[skip_br] = BNE(1, 0, int((end_t10 - skip_br) * 4));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 3;
    if (sim.run_lockstep_core0("csr_ecall_mret_trap", p, 20000)) passed++;
  }

  // Test 11: Randomized 4-Core True-Sharing Stress (variable DRAM latency 1..8)
  {
    total++;
    sim.clear_mem();
    std::vector<uint32_t> p;
    // All 4 cores execute 32 pseudo-random LFSR read/modify/write ops over 4 hot lines (0x16000..0x1603F)
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = hartid
    p.push_back(ADDI(2, 1, 1));            // x2 = seed = hartid + 1
    emit_li(p, 3, 0x16000u);               // shared hot window base
    p.push_back(ADDI(4, 0, 32));           // 32 ops per core
    size_t loop = p.size();
    // Tiny xorshift step: x2 ^= x2<<1; x2 ^= x2>>1; x2 = x2 * 7 + 3
    p.push_back(SLLI(5, 2, 1));
    p.push_back(XOR(2, 2, 5));
    p.push_back(ADDI(6, 0, 7));
    p.push_back(MUL(2, 2, 6));
    p.push_back(ADDI(2, 2, 3));
    // Index 0..15 words across 4 cache lines (offset = (x2 & 0xF) << 2)
    p.push_back(ANDI(7, 2, 0x0F));
    p.push_back(SLLI(7, 7, 2));
    p.push_back(ADD(8, 3, 7));
    p.push_back(LW(9, 8, 0));
    p.push_back(XOR(9, 9, 2));
    p.push_back(SW(9, 8, 0));
    p.push_back(ADDI(4, 4, -1));
    p.push_back(BNE(4, 0, int((loop - p.size()) * 4)));
    p.push_back(FENCE());
    // Report completion signature to MMIO[hartid]
    p.push_back(ADDI(10, 1, 0x220));
    emit_li(p, 11, 0xF0000000u);
    p.push_back(SLLI(12, 1, 2));
    p.push_back(ADD(11, 11, 12));
    p.push_back(SW(10, 11, 0));
    p.push_back(ECALL());
    sim.min_dram_lat = 1; sim.max_dram_lat = 8;
    if (sim.run_multicore("random_coherence_4core_stress", p, [](const SimHarness& s) {
          for (int c = 0; c < 4; ++c) {
            if (s.mmio_regs[c] != uint32_t(0x220 + c)) return false;
          }
          return true;
        }, 300000)) passed++;
  }

  // Test 12: Full 4-Core Parallel Dot-Product + Barrier Reduction (RV32M + L1 + L2 + TSV)
  {
    total++;
    sim.clear_mem();
    const uint32_t A_BASE = 0x18000u;
    const uint32_t B_BASE = 0x18080u;
    const uint32_t P_BASE = 0x18100u; // partial[h] at P_BASE + h*16 (separate cache lines)
    const uint32_t D_BASE = 0x18200u; // done[h]    at D_BASE + h*16
    uint32_t expected_total = 0;
    for (uint32_t i = 0; i < 32; ++i) {
      sim.write_u32(A_BASE + i * 4, i + 1);
      sim.write_u32(B_BASE + i * 4, i + 2);
      expected_total += (i + 1) * (i + 2);
    }

    std::vector<uint32_t> p;
    // Each core computes 8 elements: start = hartid * 8
    p.push_back(CSRRS(1, 0xF14, 0));       // x1 = hartid (0..3)
    p.push_back(SLLI(2, 1, 5));            // x2 = byte offset = hartid * 32
    emit_li(p, 3, A_BASE);
    p.push_back(ADD(3, 3, 2));             // x3 = &A[hartid*8]
    emit_li(p, 4, B_BASE);
    p.push_back(ADD(4, 4, 2));             // x4 = &B[hartid*8]
    p.push_back(ADDI(5, 0, 8));            // x5 = count = 8
    p.push_back(ADDI(6, 0, 0));            // x6 = partial sum = 0
    size_t loop = p.size();
    p.push_back(LW(7, 3, 0));
    p.push_back(LW(8, 4, 0));
    p.push_back(MUL(9, 7, 8));             // hardware RV32M multiply
    p.push_back(ADD(6, 6, 9));
    p.push_back(ADDI(3, 3, 4));
    p.push_back(ADDI(4, 4, 4));
    p.push_back(ADDI(5, 5, -1));
    p.push_back(BNE(5, 0, int((loop - p.size()) * 4)));
    // Store partial[hartid] & set done[hartid] = 1
    p.push_back(SLLI(10, 1, 4));           // x10 = hartid * 16
    emit_li(p, 11, P_BASE);
    p.push_back(ADD(11, 11, 10));
    p.push_back(SW(6, 11, 0));
    p.push_back(FENCE());
    emit_li(p, 12, D_BASE);
    p.push_back(ADD(12, 12, 10));
    p.push_back(ADDI(13, 0, 1));
    p.push_back(SW(13, 12, 0));
    p.push_back(FENCE());
    // Cores 1..3 also publish partial sum to MMIO[hartid] and halt
    p.push_back(BNE(1, 0, 0));             // patched -> worker_done
    size_t b_worker = p.size() - 1;
    // Core 0: wait for done[1..3], sum partial[0..3], report final total to MMIO[0]
    emit_li(p, 14, D_BASE);
    for (int h = 1; h <= 3; ++h) {
      size_t w = p.size();
      p.push_back(LW(15, 14, h * 16));
      p.push_back(BEQ(15, 0, int((w - p.size()) * 4)));
    }
    emit_li(p, 16, P_BASE);
    p.push_back(LW(17, 16, 0));            // partial[0]
    p.push_back(LW(18, 16, 16));           // partial[1]
    p.push_back(ADD(17, 17, 18));
    p.push_back(LW(18, 16, 32));           // partial[2]
    p.push_back(ADD(17, 17, 18));
    p.push_back(LW(18, 16, 48));           // partial[3]
    p.push_back(ADD(17, 17, 18));
    emit_li(p, 19, 0xF0000000u);
    p.push_back(SW(17, 19, 0));            // MMIO[0] = global dot product
    p.push_back(ECALL());
    size_t worker_done = p.size();
    p[b_worker] = BNE(1, 0, int((worker_done - b_worker) * 4));
    emit_li(p, 19, 0xF0000000u);
    p.push_back(SLLI(20, 1, 2));
    p.push_back(ADD(19, 19, 20));
    p.push_back(SW(6, 19, 0));             // MMIO[hartid] = partial[hartid]
    p.push_back(ECALL());

    sim.min_dram_lat = 1; sim.max_dram_lat = 5;
    if (sim.run_multicore("full_4core_parallel_dotprod", p, [expected_total](const SimHarness& s) {
          if (s.mmio_regs[0] != expected_total) {
            std::printf("  dot_product = %u (expected %u)\n", s.mmio_regs[0], expected_total);
            return false;
          }
          std::printf("  [4-Core Reduce] partials=[%u, %u, %u] + c0 -> total=%u (exact!)\n",
                      s.mmio_regs[1], s.mmio_regs[2], s.mmio_regs[3], s.mmio_regs[0]);
          return true;
        }, 250000)) passed++;
  }

  // Coverage & Summary Report
  std::printf("\n============================================================\n");
  std::printf(" DV SUMMARY: %d / %d TESTS PASSED | SVA ERRORS: %d\n",
              passed, total, sim.dut->sva_error_count);
  std::printf("------------------------------------------------------------\n");
  for (int c = 0; c < 4; ++c) {
    std::printf(" Core %d: retired=%-6llu  L1D hit=%-5llu miss=%-5llu wb=%-4llu\n",
                c, (unsigned long long)sim.cov.retired[c],
                (unsigned long long)sim.cov.l1d_hit[c],
                (unsigned long long)sim.cov.l1d_miss[c],
                (unsigned long long)sim.cov.l1d_wb[c]);
  }
  std::printf(" L2 LLC: hit=%-6llu miss=%-5llu evict=%-5llu\n",
              (unsigned long long)sim.cov.l2_hit,
              (unsigned long long)sim.cov.l2_miss,
              (unsigned long long)sim.cov.l2_evict);
  std::printf("============================================================\n");

  return (passed == total && sim.dut->sva_error_count == 0) ? 0 : 1;
}
