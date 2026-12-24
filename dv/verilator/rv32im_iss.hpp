// ============================================================================
// File: rv32im_iss.hpp
// Project: rv32im_3d_quadcore
// Description: Standalone C++ Golden RV32IM Reference ISS (single-hart step
//              model for lockstep RVFI commit checking against RTL).
// ============================================================================
#pragma once

#include <cstdint>
#include <cstring>
#include <vector>

struct IssCommit {
  bool     valid      = false;
  uint32_t pc         = 0;
  uint32_t insn       = 0;
  bool     rd_we      = false;
  uint32_t rd_addr    = 0;
  uint32_t rd_wdata   = 0;
  bool     mem_we     = false;
  bool     mem_re     = false;
  uint32_t mem_addr   = 0;
  uint32_t mem_wdata  = 0;
  uint32_t mem_be     = 0;
  bool     trap       = false;
  bool     halted     = false;
};

class Rv32imIss {
public:
  uint32_t hart_id = 0;
  uint32_t pc      = 0;
  uint32_t regs[32]{};
  uint32_t mstatus = 0x1800;
  uint32_t mtvec   = 0;
  uint32_t mepc    = 0;
  uint32_t mcause  = 0;
  uint64_t mcycle  = 0;
  uint64_t minstret= 0;
  bool     halted  = false;
  std::vector<uint8_t> mem;

  Rv32imIss(uint32_t id = 0, size_t mem_bytes = 256 * 1024)
      : hart_id(id), mem(mem_bytes, 0) {}

  void reset(uint32_t boot_addr) {
    pc = boot_addr;
    std::memset(regs, 0, sizeof(regs));
    mstatus  = 0x1800;
    mtvec    = 0;
    mepc     = 0;
    mcause   = 0;
    mcycle   = 0;
    minstret = 0;
    halted   = false;
  }

  uint32_t load_u32(uint32_t addr) const {
    if (addr + 3 >= mem.size()) return 0;
    return uint32_t(mem[addr]) |
           (uint32_t(mem[addr + 1]) << 8) |
           (uint32_t(mem[addr + 2]) << 16) |
           (uint32_t(mem[addr + 3]) << 24);
  }

  void store_u32(uint32_t addr, uint32_t val, uint32_t be = 0xF) {
    if (addr + 3 >= mem.size()) return;
    for (int b = 0; b < 4; ++b) {
      if (be & (1u << b)) mem[addr + b] = uint8_t((val >> (8 * b)) & 0xFF);
    }
  }

  uint32_t read_csr(uint32_t addr) const {
    switch (addr) {
      case 0x300: return mstatus;
      case 0x305: return mtvec;
      case 0x341: return mepc;
      case 0x342: return mcause;
      case 0xB00: return uint32_t(mcycle);
      case 0xB80: return uint32_t(mcycle >> 32);
      case 0xB02: return uint32_t(minstret);
      case 0xB82: return uint32_t(minstret >> 32);
      case 0xF14: return hart_id;
      default:    return 0;
    }
  }

  void write_csr(uint32_t addr, uint32_t val) {
    switch (addr) {
      case 0x300: mstatus = val; break;
      case 0x305: mtvec   = val & ~3u; break;
      case 0x341: mepc    = val & ~1u; break;
      case 0x342: mcause  = val; break;
      default: break;
    }
  }

  static int32_t sext(uint32_t val, int bits) {
    uint32_t m = 1u << (bits - 1);
    return int32_t((val ^ m) - m);
  }

  IssCommit step() {
    IssCommit c{};
    if (halted) { c.halted = true; return c; }

    uint32_t insn = load_u32(pc);
    uint32_t opc  = insn & 0x7F;
    uint32_t rd   = (insn >> 7) & 0x1F;
    uint32_t f3   = (insn >> 12) & 0x7;
    uint32_t rs1  = (insn >> 15) & 0x1F;
    uint32_t rs2  = (insn >> 20) & 0x1F;
    uint32_t f7   = (insn >> 25) & 0x7F;

    uint32_t r1 = regs[rs1];
    uint32_t r2 = regs[rs2];
    int32_t  imm_i = sext(insn >> 20, 12);
    int32_t  imm_s = sext(((insn >> 25) << 5) | ((insn >> 7) & 0x1F), 12);
    int32_t  imm_b = sext((((insn >> 31) & 1) << 12) |
                          (((insn >> 7)  & 1) << 11) |
                          (((insn >> 25) & 0x3F) << 5) |
                          (((insn >> 8)  & 0xF) << 1), 13);
    uint32_t imm_u = insn & 0xFFFFF000u;
    int32_t  imm_j = sext((((insn >> 31) & 1) << 20) |
                          (((insn >> 12) & 0xFF) << 12) |
                          (((insn >> 20) & 1) << 11) |
                          (((insn >> 21) & 0x3FF) << 1), 21);

    uint32_t next_pc = pc + 4;
    c.valid = true;
    c.pc    = pc;
    c.insn  = insn;

    auto wb = [&](uint32_t val) {
      if (rd != 0) {
        regs[rd]   = val;
        c.rd_we    = true;
        c.rd_addr  = rd;
        c.rd_wdata = val;
      }
    };

    switch (opc) {
      case 0x37: wb(imm_u); break;                          // LUI
      case 0x17: wb(pc + imm_u); break;                     // AUIPC
      case 0x6F: wb(pc + 4); next_pc = pc + imm_j; break;   // JAL
      case 0x67: wb(pc + 4); next_pc = (r1 + imm_i) & ~1u; break; // JALR
      case 0x63: {                                          // BRANCH
        bool take = false;
        switch (f3) {
          case 0: take = (r1 == r2); break;
          case 1: take = (r1 != r2); break;
          case 4: take = (int32_t(r1) < int32_t(r2)); break;
          case 5: take = (int32_t(r1) >= int32_t(r2)); break;
          case 6: take = (r1 < r2); break;
          case 7: take = (r1 >= r2); break;
        }
        if (take) next_pc = pc + imm_b;
        break;
      }
      case 0x03: {                                          // LOAD
        uint32_t addr = r1 + imm_i;
        uint32_t w = load_u32(addr & ~3u);
        uint32_t s = (w >> ((addr & 3u) * 8));
        uint32_t val = 0;
        switch (f3) {
          case 0: val = uint32_t(int32_t(int8_t(s & 0xFF))); break;   // LB
          case 1: val = uint32_t(int32_t(int16_t(s & 0xFFFF))); break;// LH
          case 2: val = w; break;                                      // LW
          case 4: val = s & 0xFF; break;                               // LBU
          case 5: val = s & 0xFFFF; break;                             // LHU
        }
        c.mem_re   = true;
        c.mem_addr = addr;
        wb(val);
        break;
      }
      case 0x23: {                                          // STORE
        uint32_t addr = r1 + imm_s;
        uint32_t off  = addr & 3u;
        uint32_t be   = 0;
        uint32_t wd   = 0;
        switch (f3 & 3) {
          case 0: be = 1u << off; wd = r2 << (off * 8); break;                  // SB
          case 1: be = (off & 2) ? 0xCu : 0x3u; wd = (off & 2) ? (r2 << 16) : (r2 & 0xFFFF); break; // SH
          case 2: be = 0xFu; wd = r2; break;                                    // SW
        }
        c.mem_we    = true;
        c.mem_addr  = addr;
        c.mem_wdata = wd;
        c.mem_be    = be;
        if ((addr & 0xF0000000u) != 0xF0000000u) {
          store_u32(addr & ~3u, wd, be);
        }
        break;
      }
      case 0x13: {                                          // OP-IMM
        uint32_t ui = uint32_t(imm_i);
        switch (f3) {
          case 0: wb(r1 + ui); break;
          case 2: wb(int32_t(r1) < imm_i ? 1u : 0u); break;
          case 3: wb(r1 < ui ? 1u : 0u); break;
          case 4: wb(r1 ^ ui); break;
          case 6: wb(r1 | ui); break;
          case 7: wb(r1 & ui); break;
          case 1: wb(r1 << (ui & 0x1F)); break;
          case 5: wb((f7 & 0x20) ? uint32_t(int32_t(r1) >> (ui & 0x1F)) : (r1 >> (ui & 0x1F))); break;
        }
        break;
      }
      case 0x33: {                                          // OP / RV32M
        if (f7 == 1) {
          uint32_t res = 0;
          switch (f3) {
            case 0: res = r1 * r2; break; // MUL
            case 1: res = uint32_t((int64_t(int32_t(r1)) * int64_t(int32_t(r2))) >> 32); break; // MULH
            case 2: res = uint32_t((int64_t(int32_t(r1)) * int64_t(uint64_t(r2))) >> 32); break;// MULHSU
            case 3: res = uint32_t((uint64_t(r1) * uint64_t(r2)) >> 32); break; // MULHU
            case 4: // DIV
              if (r2 == 0) res = 0xFFFFFFFFu;
              else if (r1 == 0x80000000u && r2 == 0xFFFFFFFFu) res = 0x80000000u;
              else res = uint32_t(int32_t(r1) / int32_t(r2));
              break;
            case 5: // DIVU
              res = (r2 == 0) ? 0xFFFFFFFFu : (r1 / r2);
              break;
            case 6: // REM
              if (r2 == 0) res = r1;
              else if (r1 == 0x80000000u && r2 == 0xFFFFFFFFu) res = 0;
              else res = uint32_t(int32_t(r1) % int32_t(r2));
              break;
            case 7: // REMU
              res = (r2 == 0) ? r1 : (r1 % r2);
              break;
          }
          wb(res);
        } else {
          switch (f3) {
            case 0: wb((f7 & 0x20) ? (r1 - r2) : (r1 + r2)); break;
            case 1: wb(r1 << (r2 & 0x1F)); break;
            case 2: wb(int32_t(r1) < int32_t(r2) ? 1u : 0u); break;
            case 3: wb(r1 < r2 ? 1u : 0u); break;
            case 4: wb(r1 ^ r2); break;
            case 5: wb((f7 & 0x20) ? uint32_t(int32_t(r1) >> (r2 & 0x1F)) : (r1 >> (r2 & 0x1F))); break;
            case 6: wb(r1 | r2); break;
            case 7: wb(r1 & r2); break;
          }
        }
        break;
      }
      case 0x0F: break;                                     // FENCE / FENCE.I
      case 0x73: {                                          // SYSTEM
        if (f3 == 0) {
          uint32_t imm12 = insn >> 20;
          if (imm12 == 0x302) {                             // MRET
            next_pc = mepc;
          } else if (imm12 == 0x000 || imm12 == 0x001) {    // ECALL / EBREAK
            c.trap = true;
            mepc   = pc;
            mcause = (imm12 == 0) ? 11u : 3u;
            if (mtvec != 0) next_pc = mtvec;
            else { halted = true; c.halted = true; }
          }
        } else {
          uint32_t csr_addr = insn >> 20;
          uint32_t oldv = read_csr(csr_addr);
          uint32_t src  = (f3 & 4) ? rs1 : r1;
          bool do_wr    = ((f3 & 3) == 1) || (src != 0);
          uint32_t newv = oldv;
          if ((f3 & 3) == 1) newv = src;
          else if ((f3 & 3) == 2) newv = oldv | src;
          else if ((f3 & 3) == 3) newv = oldv & ~src;
          if (do_wr) write_csr(csr_addr, newv);
          wb(oldv);
        }
        break;
      }
      default:
        c.trap = true;
        break;
    }

    regs[0] = 0;
    pc      = next_pc;
    minstret++;
    return c;
  }
};
