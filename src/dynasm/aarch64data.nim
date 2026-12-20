## AArch64 op tables: the Nim counterpart of dynasm-rs opmap.rs.
## Each entry is (base template bits, operand shapes, encoder form,
## relocation id). The macro matches operand shapes statically (like
## rs matching.rs) and emits a call to one runtime form in aarch64.nim
## (like rs compiler.rs commands). Bases below are transcribed from
## plugin/src/arch/aarch64/opmap.rs.

import ./relocations

type
  A64Shape* = enum
    asX     ## 64-bit integer reg (incl. xzr, dynamic Xreg)
    asW     ## 32-bit integer reg (incl. wzr, dynamic Wreg)
    asXSP   ## asX plus sp
    asWSP   ## asW plus wsp
    asB     ## scalar SIMD byte reg b0-b31
    asH     ## scalar SIMD halfword reg h0-h31
    asS     ## scalar SIMD single reg s0-s31
    asD     ## scalar SIMD double reg d0-d31
    asQ     ## scalar SIMD quad reg q0-q31
    asVeB   ## vector reg with byte elements: vN.b8/b16
    asVeH   ## vector reg with halfword elements: vN.h4/h8
    asVeS   ## vector reg with single elements: vN.s2/s4
    asVeD   ## vector reg with double elements: vN.d1/d2
    asVeQ   ## vector poly-block: vN.q1 (pmull dest)
    asImm   ## immediate: int literal or Nim expression
    asFImm  ## float immediate: float literal (fmov)
    asFZero ## fcmp #0.0 marker (float literal 0.0)
    asMemBase   ## [base]
    asMemOff    ## [base, imm]
    asMemPre    ## [base, imm], pre-indexed (trailing `pre`)
    asMemPost   ## [base], imm (post-indexed)
    asMemIdx    ## [base, index (, extend (, amount))]
    asLbl   ## label reference (fwd/bwd/glob/dyn/extaddr-free)
    asMod   ## shift/extend modifier ident (lsl/lsr/asr/ror/...)
    asPre   ## trailing `pre` marker
    asCond  ## condition name ident (eq/ne/cs/... for cset)
    asNone  ## padding for fixed-size shape arrays

  A64Form* = enum
    fRRR      ## R(0), R(5), R(16)
    fRR       ## R(0), R(16): mov reg, mvn
    fRRn      ## R(0), R(5): two-operand FP forms
    fXRR      ## R(5), R(16): cmp/tst reg (XZR dest in base)
    fRRRR     ## +R(10): madd/msub
    fRRI12    ## add/sub imm: Ubits(10,12) + lsl12 flag
    fLogicI   ## logical imm: Special LOGICAL_IMMEDIATE
    fMovI     ## plain mov imm: MOVZ pattern (WIDE_IMMEDIATE)
    fMovInv   ## mov.inverted: MOVN pattern over complement
    fMovLogic ## mov.logical: ORR bitmask pattern
    fMovWide  ## movz/movn/movk: Ubits(5,16) + hw
    fBfmI     ## lsl/lsr/asr imm aliases
    fVecShImm ## AdvSIMD shift by imm: Rd, Rn, #shift (size via vElem)
    fVecExt   ## EXT: Rd, Rn, Rm, #pos (byte index at 11, Q bit)
    fCryptoRRR ## crypto 3-reg (pmull): R(0), R(5), R(16), Q untouched
    fMemU     ## unsigned-offset ldr/str: Uscaled(10,12,s)
    fMemU0    ## byte lane ldrb/strb: Ubits(10,12), unscaled
    fMemU2    ## ldrsw: Uscaled(10,12,2)
    fMem9     ## pre/post-index ldr/str: Sbits(12,9)
    fPair     ## ldp/stp: Sscaled(15,7,s)
    fCsel     ## csel/csinc: R(0), R(5), R(16) + cond at 12
    fMemU9    ## ldur/stur: signed 9-bit unscaled at 12
    fMemX     ## register-offset ldr/str: ExtendsX + S bit
    fBr       ## b/bl/b.cond/ldr-literal + relocation
    fCbx      ## cbz/cbnz: R(0) + BCOND relocation
    fTbx      ## tbz/tbnz: split bit + TBZ relocation
    fAdr      ## adr/adrp: R(0) + ADR/ADRP relocation
    fBrReg    ## br/blr/ret reg: R(5)
    fMisc     ## fixed word: nop, ret
    fHlt      ## hlt/svc: Ubits(5,16)
    fFmovI    ## fmov S/D, #imm: Special FLOAT_IMMEDIATE at 13
    fFcmp0    ## fcmp/fcmpe with #0.0: Rn only
    fVecRRR   ## vector ALU: RRR + Q bit
    fVecRR    ## vector 2-operand (rev64): R(0), R(5) + Q bit
    fVecMovi     ## movi Vn.4S/2S/H/B, #imm8 (, lsl)
    fVecMoviD    ## movi Dn/2D, #stretched
    fDupG     ## dup Vn.<arr>, Rn/Wn: R(0), R(5), Q bit
    fCSet     ## cset: R(0) + inverted cond bits ORed in by matcher

  A64Entry* = tuple
    base: uint32
    shapes: array[5, A64Shape]
    form: A64Form
    rel: int ## -1, else AarchB/AarchBCond/AarchAdr/AarchAdrp/AarchTbz

const
  a64CondNames* = ["eq", "ne", "cs", "hs", "cc", "lo", "mi", "pl",
    "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"]
  a64CondBits* = [0, 1, 2, 2, 3, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15]

  a64ShiftMods* = ["lsl", "lsr", "asr", "ror"]
  a64ExtendMods* = ["uxtb", "uxth", "uxtw", "uxtx", "sxtb", "sxth",
    "sxtw", "sxtx", "lsl"]

proc a64Entries*(mn: string): seq[A64Entry] =
  ## All forms for a mnemonic, most specific first.
  case mn
  of "mov":
    @[
      (0xAA0003E0'u32, [asX, asX, asNone, asNone, asNone], fRR, -1),
      (0x2A0003E0'u32, [asW, asW, asNone, asNone, asNone], fRR, -1),
      # mov to/from sp is ADD with #0
      (0x91000000'u32, [asXSP, asXSP, asNone, asNone, asNone], fRRI12, -1),
      (0x11000000'u32, [asWSP, asWSP, asNone, asNone, asNone], fRRI12, -1),
      (0'u32, [asX, asImm, asNone, asNone, asNone], fMovI, -1),
      (0'u32, [asW, asImm, asNone, asNone, asNone], fMovI, -1),
    ]
  of "mov.inverted":
    @[
      (0'u32, [asX, asImm, asNone, asNone, asNone], fMovInv, -1),
      (0'u32, [asW, asImm, asNone, asNone, asNone], fMovInv, -1),
    ]
  of "mov.logical":
    @[
      (0'u32, [asX, asImm, asNone, asNone, asNone], fMovLogic, -1),
      (0'u32, [asW, asImm, asNone, asNone, asNone], fMovLogic, -1),
    ]
  of "movz":
    @[
      (0xD2800000'u32, [asX, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0xD2800000'u32, [asX, asImm, asMod, asImm, asNone], fMovWide, -1),
      (0x52800000'u32, [asW, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0x52800000'u32, [asW, asImm, asMod, asImm, asNone], fMovWide, -1),
    ]
  of "movn":
    @[
      (0x92800000'u32, [asX, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0x92800000'u32, [asX, asImm, asMod, asImm, asNone], fMovWide, -1),
      (0x12800000'u32, [asW, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0x12800000'u32, [asW, asImm, asMod, asImm, asNone], fMovWide, -1),
    ]
  of "movk":
    @[
      (0xF2800000'u32, [asX, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0xF2800000'u32, [asX, asImm, asMod, asImm, asNone], fMovWide, -1),
      (0x72800000'u32, [asW, asImm, asNone, asNone, asNone], fMovWide, -1),
      (0x72800000'u32, [asW, asImm, asMod, asImm, asNone], fMovWide, -1),
    ]
  of "add":
    @[
      (0x0E208400'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0x0E608400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0EA08400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x0EE08400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
      (0x8B000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x8B000000'u32, [asX, asX, asX, asMod, asNone], fRRR, -1),
      (0x8B000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x0B000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x0B000000'u32, [asW, asW, asW, asMod, asNone], fRRR, -1),
      (0x0B000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      # SP is legal in Rd/Rn (not Rm) of ADD shifted-register.
      (0x8B000000'u32, [asXSP, asXSP, asX, asNone, asNone], fRRR, -1),
      (0x91000000'u32, [asXSP, asXSP, asImm, asNone, asNone], fRRI12, -1),
      (0x91000000'u32, [asXSP, asXSP, asImm, asMod, asImm], fRRI12, -1),
      (0x11000000'u32, [asWSP, asWSP, asImm, asNone, asNone], fRRI12, -1),
      (0x11000000'u32, [asWSP, asWSP, asImm, asMod, asImm], fRRI12, -1),
    ]
  of "adds":
    @[
      (0xAB000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xAB000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x2B000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x2B000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0xB1000000'u32, [asX, asX, asImm, asNone, asNone], fRRI12, -1),
      (0xB1000000'u32, [asX, asX, asImm, asMod, asImm], fRRI12, -1),
      (0x31000000'u32, [asW, asW, asImm, asNone, asNone], fRRI12, -1),
      (0x31000000'u32, [asW, asW, asImm, asMod, asImm], fRRI12, -1),
    ]
  of "sub":
    @[
      (0x2E208400'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0x2E608400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x2EA08400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x2EE08400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
      (0xCB000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xCB000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x4B000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x4B000000'u32, [asW, asW, asW, asMod, asNone], fRRR, -1),
      (0x4B000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      # SP is legal in Rd/Rn (not Rm) of SUB shifted-register.
      (0xCB000000'u32, [asXSP, asXSP, asX, asNone, asNone], fRRR, -1),
      (0xD1000000'u32, [asXSP, asXSP, asImm, asNone, asNone], fRRI12, -1),
      (0xD1000000'u32, [asXSP, asXSP, asImm, asMod, asImm], fRRI12, -1),
      (0x51000000'u32, [asWSP, asWSP, asImm, asNone, asNone], fRRI12, -1),
      (0x51000000'u32, [asWSP, asWSP, asImm, asMod, asImm], fRRI12, -1),
    ]
  of "subs":
    @[
      (0xEB000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xEB000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x6B000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x6B000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0xF1000000'u32, [asX, asX, asImm, asNone, asNone], fRRI12, -1),
      (0xF1000000'u32, [asX, asX, asImm, asMod, asImm], fRRI12, -1),
      (0x71000000'u32, [asW, asW, asImm, asNone, asNone], fRRI12, -1),
      (0x71000000'u32, [asW, asW, asImm, asMod, asImm], fRRI12, -1),
    ]
  of "cmp":
    @[
      (0xEB00001F'u32, [asX, asX, asNone, asNone, asNone], fXRR, -1),
      (0xEB00001F'u32, [asX, asX, asMod, asImm, asNone], fXRR, -1),
      (0x6B00001F'u32, [asW, asW, asNone, asNone, asNone], fXRR, -1),
      (0x6B00001F'u32, [asW, asW, asMod, asImm, asNone], fXRR, -1),
      (0xF100001F'u32, [asXSP, asImm, asNone, asNone, asNone], fRRI12, -1),
      (0xF100001F'u32, [asXSP, asImm, asMod, asImm, asNone], fRRI12, -1),
      (0x7100001F'u32, [asWSP, asImm, asNone, asNone, asNone], fRRI12, -1),
      (0x7100001F'u32, [asWSP, asImm, asMod, asImm, asNone], fRRI12, -1),
    ]
  of "cmn":
    @[
      (0xAB00001F'u32, [asX, asX, asNone, asNone, asNone], fXRR, -1),
      (0xAB00001F'u32, [asX, asX, asMod, asImm, asNone], fXRR, -1),
      (0x2B00001F'u32, [asW, asW, asNone, asNone, asNone], fXRR, -1),
      (0x2B00001F'u32, [asW, asW, asMod, asImm, asNone], fXRR, -1),
      (0xB100001F'u32, [asXSP, asImm, asNone, asNone, asNone], fRRI12, -1),
      (0xB100001F'u32, [asXSP, asImm, asMod, asImm, asNone], fRRI12, -1),
      (0x3100001F'u32, [asWSP, asImm, asNone, asNone, asNone], fRRI12, -1),
      (0x3100001F'u32, [asWSP, asImm, asMod, asImm, asNone], fRRI12, -1),
    ]
  of "and":
    @[
      (0x0E201C00'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0x8A000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x8A000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x0A000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x0A000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0x92000000'u32, [asXSP, asX, asImm, asNone, asNone], fLogicI, -1),
      (0x12000000'u32, [asWSP, asW, asImm, asNone, asNone], fLogicI, -1),
    ]
  of "orr":
    @[
      (0x0EA01C00'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0xAA000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xAA000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x2A000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x2A000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0xB2000000'u32, [asXSP, asX, asImm, asNone, asNone], fLogicI, -1),
      (0x32000000'u32, [asWSP, asW, asImm, asNone, asNone], fLogicI, -1),
    ]
  of "eor":
    @[
      (0x2E201C00'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0xCA000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xCA000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x4A000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x4A000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0xD2000000'u32, [asXSP, asX, asImm, asNone, asNone], fLogicI, -1),
      (0x52000000'u32, [asWSP, asW, asImm, asNone, asNone], fLogicI, -1),
    ]
  of "bic":
    @[
      (0x0E601C00'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
    ]
  of "ands":
    @[
      (0xEA000000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0xEA000000'u32, [asX, asX, asX, asMod, asImm], fRRR, -1),
      (0x6A000000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x6A000000'u32, [asW, asW, asW, asMod, asImm], fRRR, -1),
      (0xF2000000'u32, [asX, asX, asImm, asNone, asNone], fLogicI, -1),
      (0x72000000'u32, [asW, asW, asImm, asNone, asNone], fLogicI, -1),
    ]
  of "tst":
    @[
      (0xEA00001F'u32, [asX, asX, asNone, asNone, asNone], fXRR, -1),
      (0xEA00001F'u32, [asX, asX, asMod, asImm, asNone], fXRR, -1),
      (0x6A00001F'u32, [asW, asW, asNone, asNone, asNone], fXRR, -1),
      (0x6A00001F'u32, [asW, asW, asMod, asImm, asNone], fXRR, -1),
      (0xF200001F'u32, [asX, asImm, asNone, asNone, asNone], fLogicI, -1),
      (0x7200001F'u32, [asW, asImm, asNone, asNone, asNone], fLogicI, -1),
    ]
  of "mvn":
    @[
      (0xAA2003E0'u32, [asX, asX, asNone, asNone, asNone], fRR, -1),
      (0xAA2003E0'u32, [asX, asX, asMod, asImm, asNone], fRR, -1),
      (0x2A2003E0'u32, [asW, asW, asNone, asNone, asNone], fRR, -1),
      (0x2A2003E0'u32, [asW, asW, asMod, asImm, asNone], fRR, -1),
    ]
  of "neg":
    @[
      (0xCB0003E0'u32, [asX, asX, asNone, asNone, asNone], fRR, -1),
      (0xCB0003E0'u32, [asX, asX, asMod, asImm, asNone], fRR, -1),
      (0x4B0003E0'u32, [asW, asW, asNone, asNone, asNone], fRR, -1),
      (0x4B0003E0'u32, [asW, asW, asMod, asImm, asNone], fRR, -1),
    ]
  of "lsl":
    @[
      (0x9AC02000'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1AC02000'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0xD3400000'u32, [asX, asX, asImm, asNone, asNone], fBfmI, -1),
      (0x53000000'u32, [asW, asW, asImm, asNone, asNone], fBfmI, -1),
    ]
  of "lsr":
    @[
      (0x9AC02400'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1AC02400'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0xD340FC00'u32, [asX, asX, asImm, asNone, asNone], fBfmI, -1),
      (0x53007C00'u32, [asW, asW, asImm, asNone, asNone], fBfmI, -1),
    ]
  of "asr":
    @[
      (0x9AC02800'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1AC02800'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
      (0x9340FC00'u32, [asX, asX, asImm, asNone, asNone], fBfmI, -1),
      (0x13007C00'u32, [asW, asW, asImm, asNone, asNone], fBfmI, -1),
    ]
  of "mul":
    @[
      (0x0E209C00'u32, [asVeB, asVeB, asVeB, asNone, asNone], fVecRRR, -1),
      (0x0E609C00'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0EA09C00'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x9B007C00'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1B007C00'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
    ]
  of "madd":
    @[
      (0x9B000000'u32, [asX, asX, asX, asX, asNone], fRRRR, -1),
      (0x1B000000'u32, [asW, asW, asW, asW, asNone], fRRRR, -1),
    ]
  of "msub":
    @[
      (0x9B008000'u32, [asX, asX, asX, asX, asNone], fRRRR, -1),
      (0x1B008000'u32, [asW, asW, asW, asW, asNone], fRRRR, -1),
    ]
  of "sdiv":
    @[
      (0x9AC00C00'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1AC00C00'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
    ]
  of "udiv":
    @[
      (0x9AC00800'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
      (0x1AC00800'u32, [asW, asW, asW, asNone, asNone], fRRR, -1),
    ]
  of "smulh":
    @[
      (0x9B407C00'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
    ]
  of "umulh":
    @[
      (0x9BC07C00'u32, [asX, asX, asX, asNone, asNone], fRRR, -1),
    ]
  # Extend aliases are SBFX/UBFX with immr=0 baked into the base
  # (imms = width-1 in bits 10..15); fRRn writes Rd/Rn fields.
  of "sxtb":
    @[
      (0x93401C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
      (0x13001C00'u32, [asW, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "sxth":
    @[
      (0x93403C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
      (0x13003C00'u32, [asW, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "sxtw":
    @[
      (0x93407C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "uxtb":
    @[
      (0x53001C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
      (0x53001C00'u32, [asW, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "uxth":
    @[
      (0x53003C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
      (0x53003C00'u32, [asW, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "uxtw":
    @[
      (0xD3407C00'u32, [asX, asW, asNone, asNone, asNone], fRRn, -1),
    ]
  of "ldr":
    @[
      (0xF9400000'u32, [asX, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xF9400000'u32, [asX, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xB9400000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xB9400000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xF8400C00'u32, [asX, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xB8400C00'u32, [asW, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xF8400400'u32, [asX, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xB8400400'u32, [asW, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xF8600800'u32, [asX, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xB8600800'u32, [asW, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x58000000'u32, [asX, asLbl, asNone, asNone, asNone], fBr, AarchBCond),
      (0x18000000'u32, [asW, asLbl, asNone, asNone, asNone], fBr, AarchBCond),
      # SIMD&FP: unsigned-offset scales are the access log2 size
      # (B unscaled, H/1, S/2, D/3, Q/4).
      (0x3D400000'u32, [asB, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x3D400000'u32, [asB, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x7D400000'u32, [asH, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x7D400000'u32, [asH, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xBD400000'u32, [asS, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xBD400000'u32, [asS, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xFD400000'u32, [asD, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xFD400000'u32, [asD, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x3DC00000'u32, [asQ, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x3DC00000'u32, [asQ, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x3C400C00'u32, [asB, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x7C400C00'u32, [asH, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xBC400C00'u32, [asS, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xFC400C00'u32, [asD, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x3CC00C00'u32, [asQ, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x3C400400'u32, [asB, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x7C400400'u32, [asH, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xBC400400'u32, [asS, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xFC400400'u32, [asD, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x3CC00400'u32, [asQ, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x3C600800'u32, [asB, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x7C600800'u32, [asH, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xBC600800'u32, [asS, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xFC600800'u32, [asD, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x3CE00800'u32, [asQ, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x1C000000'u32, [asS, asLbl, asNone, asNone, asNone], fBr, AarchBCond),
      (0x5C000000'u32, [asD, asLbl, asNone, asNone, asNone], fBr, AarchBCond),
      (0x9C000000'u32, [asQ, asLbl, asNone, asNone, asNone], fBr, AarchBCond),
    ]
  of "ldrsw":
    @[
      (0xB9800000'u32, [asX, asMemOff, asNone, asNone, asNone], fMemU2, -1),
      (0xB9800000'u32, [asX, asMemBase, asNone, asNone, asNone], fMemU2, -1),
    ]
  of "str":
    @[
      (0xF9000000'u32, [asX, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xF9000000'u32, [asX, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xB9000000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xB9000000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xF8000C00'u32, [asX, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xB8000C00'u32, [asW, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xF8000400'u32, [asX, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xB8000400'u32, [asW, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xF8200800'u32, [asX, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xB8200800'u32, [asW, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x3D000000'u32, [asB, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x3D000000'u32, [asB, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x7D000000'u32, [asH, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x7D000000'u32, [asH, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xBD000000'u32, [asS, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xBD000000'u32, [asS, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0xFD000000'u32, [asD, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0xFD000000'u32, [asD, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x3D800000'u32, [asQ, asMemOff, asNone, asNone, asNone], fMemU, -1),
      (0x3D800000'u32, [asQ, asMemBase, asNone, asNone, asNone], fMemU, -1),
      (0x3C000C00'u32, [asB, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x7C000C00'u32, [asH, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xBC000C00'u32, [asS, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0xFC000C00'u32, [asD, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x3C800C00'u32, [asQ, asMemPre, asNone, asNone, asNone], fMem9, -1),
      (0x3C000400'u32, [asB, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x7C000400'u32, [asH, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xBC000400'u32, [asS, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0xFC000400'u32, [asD, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x3C800400'u32, [asQ, asMemBase, asImm, asNone, asNone], fMem9, -1),
      (0x3C200800'u32, [asB, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x7C200800'u32, [asH, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xBC200800'u32, [asS, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0xFC200800'u32, [asD, asMemIdx, asNone, asNone, asNone], fMemX, -1),
      (0x3CA00800'u32, [asQ, asMemIdx, asNone, asNone, asNone], fMemX, -1),
    ]
  of "ldrb":
    @[
      # Byte load, zero-extended into Wt (upper Xt bits cleared by
      # the 32-bit write): LDRB Wt, [Xn{, #imm}] — imm 0-4095.
      (0x39400000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU0, -1),
      (0x39400000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU0, -1),
    ]
  of "strb":
    @[
      # Byte store from Wt/WZR: STRB Wt, [Xn{, #imm}] — imm 0-4095.
      (0x39000000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU0, -1),
      (0x39000000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU0, -1),
    ]
  of "ldp":
    @[
      (0xA9400000'u32, [asX, asX, asMemOff, asNone, asNone], fPair, -1),
      (0xA9400000'u32, [asX, asX, asMemBase, asNone, asNone], fPair, -1),
      (0x29400000'u32, [asW, asW, asMemOff, asNone, asNone], fPair, -1),
      (0x29400000'u32, [asW, asW, asMemBase, asNone, asNone], fPair, -1),
      (0xA9C00000'u32, [asX, asX, asMemPre, asNone, asNone], fPair, -1),
      (0x29C00000'u32, [asW, asW, asMemPre, asNone, asNone], fPair, -1),
      (0xA8C00000'u32, [asX, asX, asMemBase, asImm, asNone], fPair, -1),
      (0x28C00000'u32, [asW, asW, asMemBase, asImm, asNone], fPair, -1),
    ]
  of "stp":
    @[
      (0xA9000000'u32, [asX, asX, asMemOff, asNone, asNone], fPair, -1),
      (0xA9000000'u32, [asX, asX, asMemBase, asNone, asNone], fPair, -1),
      (0x29000000'u32, [asW, asW, asMemOff, asNone, asNone], fPair, -1),
      (0x29000000'u32, [asW, asW, asMemBase, asNone, asNone], fPair, -1),
      (0xA9800000'u32, [asX, asX, asMemPre, asNone, asNone], fPair, -1),
      (0x29800000'u32, [asW, asW, asMemPre, asNone, asNone], fPair, -1),
      (0xA8800000'u32, [asX, asX, asMemBase, asImm, asNone], fPair, -1),
      (0x28800000'u32, [asW, asW, asMemBase, asImm, asNone], fPair, -1),
    ]
  of "b":
    @[
      (0x14000000'u32, [asLbl, asNone, asNone, asNone, asNone], fBr, AarchB),
    ]
  of "b.cond":
    @[
      # base ORed with the 4-bit condition at macro expansion time;
      # rel id filled in by the matcher (always BCOND here).
      (0x54000000'u32, [asLbl, asNone, asNone, asNone, asNone], fBr, AarchBCond),
    ]
  of "bl":
    @[
      (0x94000000'u32, [asLbl, asNone, asNone, asNone, asNone], fBr, AarchB),
    ]
  of "br":
    @[
      (0xD61F0000'u32, [asX, asNone, asNone, asNone, asNone], fBrReg, -1),
    ]
  of "blr":
    @[
      (0xD63F0000'u32, [asX, asNone, asNone, asNone, asNone], fBrReg, -1),
    ]
  of "ret":
    @[
      (0xD65F0000'u32, [asX, asNone, asNone, asNone, asNone], fBrReg, -1),
      (0xD65F03C0'u32, [asNone, asNone, asNone, asNone, asNone], fMisc, -1),
    ]
  of "cbz":
    @[
      (0xB4000000'u32, [asX, asLbl, asNone, asNone, asNone], fCbx, AarchBCond),
      (0x34000000'u32, [asW, asLbl, asNone, asNone, asNone], fCbx, AarchBCond),
    ]
  of "cbnz":
    @[
      (0xB5000000'u32, [asX, asLbl, asNone, asNone, asNone], fCbx, AarchBCond),
      (0x35000000'u32, [asW, asLbl, asNone, asNone, asNone], fCbx, AarchBCond),
    ]
  of "cset":
    @[
      # CSET Wd, cond = CSINC Wd, WZR, WZR, !cond. The inverted cond
      # field is ORed into the zero cond slot by the matcher (fCSet).
      (0x1A9F07E0'u32, [asW, asCond, asNone, asNone, asNone], fCSet, -1),
      (0x9A9F07E0'u32, [asX, asCond, asNone, asNone, asNone], fCSet, -1),
    ]
  of "csel":
    @[
      # Conditional select: cond field ORed in directly (no inversion;
      # al/nv permitted: always/never select).
      (0x9A800000'u32, [asX, asX, asX, asCond, asNone], fCsel, -1),
      (0x1A800000'u32, [asW, asW, asW, asCond, asNone], fCsel, -1),
    ]
  of "csinc":
    @[
      (0x9A800400'u32, [asX, asX, asX, asCond, asNone], fCsel, -1),
      (0x1A800400'u32, [asW, asW, asW, asCond, asNone], fCsel, -1),
    ]
  of "ldur":
    @[
      # Unscaled signed 9-bit offset (-256..255), no writeback.
      (0xF8400000'u32, [asX, asMemOff, asNone, asNone, asNone], fMemU9, -1),
      (0xF8400000'u32, [asX, asMemBase, asNone, asNone, asNone], fMemU9, -1),
      (0xB8400000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU9, -1),
      (0xB8400000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU9, -1),
    ]
  of "stur":
    @[
      (0xF8000000'u32, [asX, asMemOff, asNone, asNone, asNone], fMemU9, -1),
      (0xF8000000'u32, [asX, asMemBase, asNone, asNone, asNone], fMemU9, -1),
      (0xB8000000'u32, [asW, asMemOff, asNone, asNone, asNone], fMemU9, -1),
      (0xB8000000'u32, [asW, asMemBase, asNone, asNone, asNone], fMemU9, -1),
    ]
  of "tbz":
    @[
      (0x36000000'u32, [asX, asImm, asLbl, asNone, asNone], fTbx, AarchTbz),
      (0x36000000'u32, [asW, asImm, asLbl, asNone, asNone], fTbx, AarchTbz),
    ]
  of "tbnz":
    @[
      (0x37000000'u32, [asX, asImm, asLbl, asNone, asNone], fTbx, AarchTbz),
      (0x37000000'u32, [asW, asImm, asLbl, asNone, asNone], fTbx, AarchTbz),
    ]
  of "adr":
    @[
      (0x10000000'u32, [asX, asLbl, asNone, asNone, asNone], fAdr, AarchAdr),
    ]
  of "adrp":
    @[
      (0x90000000'u32, [asX, asLbl, asNone, asNone, asNone], fAdr, AarchAdrp),
    ]
  of "fmov":
    @[
      (0x1E204000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E604000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
      (0x1E201000'u32, [asS, asFImm, asNone, asNone, asNone], fFmovI, -1),
      (0x1E601000'u32, [asD, asFImm, asNone, asNone, asNone], fFmovI, -1),
      (0x1E270000'u32, [asS, asW, asNone, asNone, asNone], fRRn, -1),
      (0x9E670000'u32, [asD, asX, asNone, asNone, asNone], fRRn, -1),
      (0x1E260000'u32, [asW, asS, asNone, asNone, asNone], fRRn, -1),
      (0x9E660000'u32, [asX, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fadd":
    @[
      (0x1E202800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E602800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x0E401400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0E20D400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x0E60D400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fsub":
    @[
      (0x1E203800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E603800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x0EC01400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0EA0D400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x0EE0D400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fmul":
    @[
      (0x1E200800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E600800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x2E401C00'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x2E20DC00'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x2E60DC00'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fdiv":
    @[
      (0x1E201800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E601800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x2E403C00'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x2E20FC00'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x2E60FC00'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fmax":
    @[
      (0x1E204800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E604800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x0E403400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0E20F400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x0E60F400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fmin":
    @[
      (0x1E205800'u32, [asS, asS, asS, asNone, asNone], fRRR, -1),
      (0x1E605800'u32, [asD, asD, asD, asNone, asNone], fRRR, -1),
      (0x0EC03400'u32, [asVeH, asVeH, asVeH, asNone, asNone], fVecRRR, -1),
      (0x0EA0F400'u32, [asVeS, asVeS, asVeS, asNone, asNone], fVecRRR, -1),
      (0x0EE0F400'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "fneg":
    @[
      (0x1E214000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E614000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fabs":
    @[
      (0x1E20C000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E60C000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fsqrt":
    @[
      (0x1E21C000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E61C000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fcmp":
    @[
      (0x1E202000'u32, [asS, asS, asNone, asNone, asNone], fXRR, -1),
      (0x1E602000'u32, [asD, asD, asNone, asNone, asNone], fXRR, -1),
      (0x1E202008'u32, [asS, asFZero, asNone, asNone, asNone], fFcmp0, -1),
      (0x1E602008'u32, [asD, asFZero, asNone, asNone, asNone], fFcmp0, -1),
    ]
  of "fcmpe":
    @[
      (0x1E202010'u32, [asS, asS, asNone, asNone, asNone], fXRR, -1),
      (0x1E602010'u32, [asD, asD, asNone, asNone, asNone], fXRR, -1),
      (0x1E202018'u32, [asS, asFZero, asNone, asNone, asNone], fFcmp0, -1),
      (0x1E602018'u32, [asD, asFZero, asNone, asNone, asNone], fFcmp0, -1),
    ]
  of "scvtf":
    @[
      (0x1E220000'u32, [asS, asW, asNone, asNone, asNone], fRRn, -1),
      (0x9E220000'u32, [asS, asX, asNone, asNone, asNone], fRRn, -1),
      (0x1E620000'u32, [asD, asW, asNone, asNone, asNone], fRRn, -1),
      (0x9E620000'u32, [asD, asX, asNone, asNone, asNone], fRRn, -1),
    ]
  of "ucvtf":
    @[
      (0x1E230000'u32, [asS, asW, asNone, asNone, asNone], fRRn, -1),
      (0x9E230000'u32, [asS, asX, asNone, asNone, asNone], fRRn, -1),
      (0x1E630000'u32, [asD, asW, asNone, asNone, asNone], fRRn, -1),
      (0x9E630000'u32, [asD, asX, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fcvtzs":
    @[
      (0x1E380000'u32, [asW, asS, asNone, asNone, asNone], fRRn, -1),
      (0x9E380000'u32, [asX, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E780000'u32, [asW, asD, asNone, asNone, asNone], fRRn, -1),
      (0x9E780000'u32, [asX, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fcvtzu":
    @[
      (0x1E390000'u32, [asW, asS, asNone, asNone, asNone], fRRn, -1),
      (0x9E390000'u32, [asX, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E790000'u32, [asW, asD, asNone, asNone, asNone], fRRn, -1),
      (0x9E790000'u32, [asX, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "fcvt":
    @[
      (0x1E624000'u32, [asS, asD, asNone, asNone, asNone], fRRn, -1),
      (0x1E22C000'u32, [asD, asS, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frintn":
    # Bases pinned against Apple clang 16 (`clang -arch arm64 -c`).
    @[
      (0x1E244000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E644000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frintp":
    @[
      (0x1E24C000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E64C000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frintm":
    @[
      (0x1E254000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E654000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frintz":
    @[
      (0x1E25C000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E65C000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frinta":
    @[
      (0x1E264000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E664000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frintx":
    @[
      (0x1E274000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E674000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "frinti":
    @[
      (0x1E27C000'u32, [asS, asS, asNone, asNone, asNone], fRRn, -1),
      (0x1E67C000'u32, [asD, asD, asNone, asNone, asNone], fRRn, -1),
    ]
  of "dup":
    @[
      (0x0E010C00'u32, [asVeB, asW, asNone, asNone, asNone], fDupG, -1),
      (0x0E010C00'u32, [asVeB, asX, asNone, asNone, asNone], fDupG, -1),
      (0x0E020C00'u32, [asVeH, asW, asNone, asNone, asNone], fDupG, -1),
      (0x0E020C00'u32, [asVeH, asX, asNone, asNone, asNone], fDupG, -1),
      (0x0E040C00'u32, [asVeS, asW, asNone, asNone, asNone], fDupG, -1),
      (0x0E040C00'u32, [asVeS, asX, asNone, asNone, asNone], fDupG, -1),
      (0x0E080C00'u32, [asVeD, asW, asNone, asNone, asNone], fDupG, -1),
      (0x0E080C00'u32, [asVeD, asX, asNone, asNone, asNone], fDupG, -1),
    ]
  of "movi":
    @[
      (0x0F000400'u32, [asVeS, asImm, asNone, asNone, asNone], fVecMovi, -1),
      (0x0F000400'u32, [asVeS, asImm, asMod, asImm, asNone], fVecMovi, -1),
      (0x0F008400'u32, [asVeH, asImm, asNone, asNone, asNone], fVecMovi, -1),
      (0x0F008400'u32, [asVeH, asImm, asMod, asImm, asNone], fVecMovi, -1),
      (0x0F00E400'u32, [asVeB, asImm, asNone, asNone, asNone], fVecMovi, -1),
      (0x2F00E400'u32, [asVeD, asImm, asNone, asNone, asNone], fVecMoviD, -1),
    ]
  of "shl":
    # AdvSIMD shift left by immediate. One base for all element sizes
    # (size rides in the immh:immb field, computed by the encoder from
    # vElem); Q bit set from the arrangement. Bases pinned against
    # llvm-mc (e.g. shl v0.4s,v1.4s,#16 = 0x4F305420).
    @[
      (0x0F005400'u32, [asVeB, asVeB, asImm, asNone, asNone], fVecShImm, -1),
      (0x0F005400'u32, [asVeH, asVeH, asImm, asNone, asNone], fVecShImm, -1),
      (0x0F005400'u32, [asVeS, asVeS, asImm, asNone, asNone], fVecShImm, -1),
      (0x0F005400'u32, [asVeD, asVeD, asImm, asNone, asNone], fVecShImm, -1),
    ]
  of "ushr":
    # AdvSIMD unsigned shift right by immediate (logical; the ChaCha
    # rotr half alongside shl). Same shared-base shape as shl
    # (e.g. ushr v0.4s,v1.4s,#16 = 0x6F300420).
    @[
      (0x2F000400'u32, [asVeB, asVeB, asImm, asNone, asNone], fVecShImm, -1),
      (0x2F000400'u32, [asVeH, asVeH, asImm, asNone, asNone], fVecShImm, -1),
      (0x2F000400'u32, [asVeS, asVeS, asImm, asNone, asNone], fVecShImm, -1),
      (0x2F000400'u32, [asVeD, asVeD, asImm, asNone, asNone], fVecShImm, -1),
    ]
  of "ext":
    # EXT: byte extract for lane shuffles (ChaCha diagonal: vextq_u32).
    # All three regs share the byte arrangement; Q picks 8b vs 16b.
    # e.g. ext v0.16b,v1.16b,v2.16b,#4 = 0x6E022020.
    @[
      (0x2E000000'u32, [asVeB, asVeB, asVeB, asImm, asNone], fVecExt, -1),
    ]
  of "pmull":
    # Carryless multiply, low halves: Vd.1q = Vn.1d * Vm.1d.
    # Bit 30 is part of the opcode (0 = low), NOT the Q bit, so the
    # form never touches it; dest is always the full 128-bit block.
    # e.g. pmull v0.1q,v1.1d,v2.1d = 0x0EE2E020.
    @[
      (0x0EE0E000'u32, [asVeQ, asVeD, asVeD, asNone, asNone], fCryptoRRR, -1),
    ]
  of "pmull2":
    # Carryless multiply, high halves: Vd.1q = Vn.2d[1] * Vm.2d[1].
    # e.g. pmull2 v0.1q,v1.2d,v2.2d = 0x4EE2E020.
    @[
      (0x4EE0E000'u32, [asVeQ, asVeD, asVeD, asNone, asNone], fCryptoRRR, -1),
    ]
  of "rev64":
    # Reverse byte order within each 64-bit lane (GHASH bswap half).
    # Per-size bases like the integer ALU; Q picks 8b vs 16b.
    # e.g. rev64 v0.16b,v1.16b = 0x4E200820.
    @[
      (0x0E200800'u32, [asVeB, asVeB, asNone, asNone, asNone], fVecRR, -1),
      (0x0E600800'u32, [asVeH, asVeH, asNone, asNone, asNone], fVecRR, -1),
      (0x0EA00800'u32, [asVeS, asVeS, asNone, asNone, asNone], fVecRR, -1),
    ]
  of "trn1":
    # Transpose low halves: Vd = Vn.lo : Vm.lo (GHASH unpacklo).
    # Q picks the width; GHASH uses .2d.
    # e.g. trn1 v0.2d,v1.2d,v2.2d = 0x4EC22820.
    @[
      (0x0EC02800'u32, [asVeD, asVeD, asVeD, asNone, asNone], fVecRRR, -1),
    ]
  of "nop":
    @[
      (0xD503201F'u32, [asNone, asNone, asNone, asNone, asNone], fMisc, -1),
    ]
  of "hlt":
    @[
      (0xD4400000'u32, [asImm, asNone, asNone, asNone, asNone], fHlt, -1),
    ]
  of "svc":
    @[
      (0xD4000001'u32, [asImm, asNone, asNone, asNone, asNone], fHlt, -1),
    ]
  else:
    @[]

proc a64Mnemonics*(): array[94, string] =
  ["mov", "mov.inverted", "mov.logical", "movz", "movn", "movk",
    "add", "adds", "sub", "subs", "cmp", "cmn",
    "and", "orr", "eor", "ands", "tst", "mvn", "neg",
    "lsl", "lsr", "asr", "mul", "madd", "msub", "sdiv", "udiv",
    "ldr", "str", "ldrb", "strb", "ldp", "stp",
    "csel", "csinc", "ldur", "stur",
    "b", "bl", "br", "blr", "ret", "cbz", "cbnz", "tbz", "tbnz",
    "adr", "adrp", "nop", "hlt", "svc", "fmov", "fadd", "fsub",
    "fmul", "fdiv", "fmax", "fmin", "fneg", "fabs", "fsqrt",
    "fcmp", "fcmpe", "scvtf", "ucvtf", "fcvtzs", "fcvtzu", "fcvt",
    "frintn", "frintp", "frintm", "frintz", "frinta", "frintx", "frinti",
    "dup", "movi", "shl", "ushr", "ext", "pmull", "pmull2", "rev64",
    "trn1", "bic", "smulh", "umulh", "ldrsw", "sxtb", "sxth", "sxtw",
    "uxtb", "uxth", "uxtw"]
