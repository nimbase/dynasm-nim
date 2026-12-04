import unittest
import dynasm

# AArch64 SIMD/FP tests: byte-exact golden vectors.
#
# Every expected word was produced by Apple clang 16 targeting
# aarch64 (`clang -target aarch64 -c`), which serves as the
# ground-truth oracle. The vector arrangement syntax vN.s4 follows
# dynasm-rs (element letter first; ARM's lane-first `vN.4s` is
# unparseable in both Rust and Nim).
#
# NOTE: on other hosts the golden tests below verify bytes only and
# the execution test at the bottom runs solely on AArch64 hardware
# (dependency-free scalar-loop oracle).

proc word(code: seq[byte], idx: int): uint32 =
  uint32(code[idx]) or (uint32(code[idx+1]) shl 8) or
    (uint32(code[idx+2]) shl 16) or (uint32(code[idx+3]) shl 24)

test "aarch64 fmov forms":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    fmov s0, s1
    fmov d2, d3
    fmov s4, 1.0
    fmov d5, 2.5
    fmov s0, w0
    fmov w1, s2
    fmov d0, x0
    fmov x1, d2
    fmov s6, 1
    ret()
  let code = ops.finalize()
  check code.len == 10 * 4
  check word(code, 0) == 0x1E204020'u32
  check word(code, 4) == 0x1E604062'u32
  check word(code, 8) == 0x1E2E1004'u32
  check word(code, 12) == 0x1E609005'u32
  check word(code, 16) == 0x1E270000'u32
  check word(code, 20) == 0x1E260041'u32
  check word(code, 24) == 0x9E670000'u32
  check word(code, 28) == 0x9E660041'u32
  check word(code, 32) == 0x1E2E1006'u32 # int 1 coerced to 1.0f
  check word(code, 36) == 0xD65F03C0'u32

test "aarch64 scalar FP arithmetic":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    fadd s0, s1, s2
    fadd d0, d1, d2
    fsub s0, s1, s2
    fmul d0, d1, d2
    fdiv s0, s1, s2
    fmax d0, d1, d2
    fmin s0, s1, s2
    fneg s0, s1
    fabs d0, d1
    fsqrt s0, s1
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x1E222820'u32
  check word(code, 4) == 0x1E622820'u32
  check word(code, 8) == 0x1E223820'u32
  check word(code, 12) == 0x1E620820'u32
  check word(code, 16) == 0x1E221820'u32
  check word(code, 20) == 0x1E624820'u32
  check word(code, 24) == 0x1E225820'u32
  check word(code, 28) == 0x1E214020'u32
  check word(code, 32) == 0x1E60C020'u32
  check word(code, 36) == 0x1E21C020'u32
  check word(code, 40) == 0xD65F03C0'u32

test "aarch64 fcmp and conversions":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    fcmp s0, s1
    fcmp d0, 0.0
    fcmpe s0, s1
    scvtf s0, w0
    scvtf d0, x1
    ucvtf s0, w0
    ucvtf d0, x1
    fcvtzs w0, s0
    fcvtzs x1, d2
    fcvtzu w0, s0
    fcvt s0, d0
    fcvt d0, s0
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x1E212000'u32
  check word(code, 4) == 0x1E602008'u32
  check word(code, 8) == 0x1E212010'u32
  check word(code, 12) == 0x1E220000'u32
  check word(code, 16) == 0x9E620020'u32
  check word(code, 20) == 0x1E230000'u32
  check word(code, 24) == 0x9E630020'u32
  check word(code, 28) == 0x1E380000'u32
  check word(code, 32) == 0x9E780041'u32
  check word(code, 36) == 0x1E390000'u32
  check word(code, 40) == 0x1E624000'u32
  check word(code, 44) == 0x1E22C000'u32
  check word(code, 48) == 0xD65F03C0'u32

test "aarch64 frint rounding family":
  # Scalar FP rounding (floor/ceil/trunc/nearest live here; vancode's
  # Math.floor/ceil/trunc lanes use frintm/frintp/frintz on ARM64 and
  # roundsd on x64). Every word below was produced by Apple clang 16
  # targeting aarch64.
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    frintn s3, s7
    frintp s3, s7
    frintm s3, s7
    frintz s3, s7
    frinta s3, s7
    frintx s3, s7
    frinti s3, s7
    frintn d3, d7
    frintp d3, d7
    frintm d3, d7
    frintz d3, d7
    frinta d3, d7
    frintx d3, d7
    frinti d3, d7
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x1E2440E3'u32
  check word(code, 4) == 0x1E24C0E3'u32
  check word(code, 8) == 0x1E2540E3'u32
  check word(code, 12) == 0x1E25C0E3'u32
  check word(code, 16) == 0x1E2640E3'u32
  check word(code, 20) == 0x1E2740E3'u32
  check word(code, 24) == 0x1E27C0E3'u32
  check word(code, 28) == 0x1E6440E3'u32
  check word(code, 32) == 0x1E64C0E3'u32
  check word(code, 36) == 0x1E6540E3'u32
  check word(code, 40) == 0x1E65C0E3'u32
  check word(code, 44) == 0x1E6640E3'u32
  check word(code, 48) == 0x1E6740E3'u32
  check word(code, 52) == 0x1E67C0E3'u32
  check word(code, 56) == 0xD65F03C0'u32

test "aarch64 dup and movi":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    dup v0.s4, w0
    dup v1.d2, x1
    movi v0.s4, 0xFF
    movi v0.s4, 0xFF, lsl, 8
    movi v0.s4, 0xFF, lsl, 16
    movi v2.d2, 0xFF00FF00FF00FF00
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x4E040C00'u32
  check word(code, 4) == 0x4E080C21'u32
  check word(code, 8) == 0x4F0707E0'u32
  check word(code, 12) == 0x4F0727E0'u32
  check word(code, 16) == 0x4F0747E0'u32
  check word(code, 20) == 0x6F05E542'u32
  check word(code, 24) == 0xD65F03C0'u32

test "aarch64 vector integer ALU":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    add v0.s4, v1.s4, v2.s4
    add v0.d2, v1.d2, v2.d2
    add v0.b16, v1.b16, v2.b16
    sub v0.h8, v1.h8, v2.h8
    mul v0.s4, v1.s4, v2.s4
    `and` v0.b16, v1.b16, v2.b16
    orr v0.b16, v1.b16, v2.b16
    eor v0.b16, v1.b16, v2.b16
    bic v0.b16, v1.b16, v2.b16
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x4EA28420'u32
  check word(code, 4) == 0x4EE28420'u32
  check word(code, 8) == 0x4E228420'u32
  check word(code, 12) == 0x6E628420'u32
  check word(code, 16) == 0x4EA29C20'u32
  check word(code, 20) == 0x4E221C20'u32
  check word(code, 24) == 0x4EA21C20'u32
  check word(code, 28) == 0x6E221C20'u32
  check word(code, 32) == 0x4E621C20'u32
  check word(code, 36) == 0xD65F03C0'u32

test "aarch64 vector FP ALU":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    fadd v0.s4, v1.s4, v2.s4
    fadd v0.d2, v1.d2, v2.d2
    fsub v0.h8, v1.h8, v2.h8
    fmul v0.s4, v1.s4, v2.s4
    fdiv v0.s4, v1.s4, v2.s4
    fmax v0.d2, v1.d2, v2.d2
    fmin v0.s4, v1.s4, v2.s4
    ret()
  let code = ops.finalize()
  # NOTE: half-precision (h8 here) needs ARMv8.2+FP16 hardware.
  check word(code, 0) == 0x4E22D420'u32
  check word(code, 4) == 0x4E62D420'u32
  check word(code, 8) == 0x4EC21420'u32
  check word(code, 12) == 0x6E22DC20'u32
  check word(code, 16) == 0x6E22FC20'u32
  check word(code, 20) == 0x4E62F420'u32
  check word(code, 24) == 0x4EA2F420'u32
  check word(code, 28) == 0xD65F03C0'u32

test "aarch64 vector shifts (shl/ushr)":
  # Goldens from llvm-mc --show-encoding (aarch64). shl is a Nim
  # keyword, hence backticks inside dynasm blocks.
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    `shl` v0.b16, v1.b16, 3
    `shl` v0.h8, v1.h8, 8
    `shl` v0.s4, v1.s4, 16
    `shl` v0.s4, v1.s4, 0
    `shl` v0.s4, v1.s4, 31
    `shl` v0.s2, v1.s2, 16
    `shl` v0.d2, v1.d2, 40
    ushr v0.b16, v1.b16, 3
    ushr v0.h8, v1.h8, 8
    ushr v0.s4, v1.s4, 16
    ushr v0.s4, v1.s4, 32
    ushr v0.s4, v1.s4, 1
    ushr v0.s2, v1.s2, 16
    ushr v0.d2, v1.d2, 40
    ret()
  let code = ops.finalize()
  check code.len == 15 * 4
  check word(code, 0) == 0x4F0B5420'u32
  check word(code, 4) == 0x4F185420'u32
  check word(code, 8) == 0x4F305420'u32
  check word(code, 12) == 0x4F205420'u32
  check word(code, 16) == 0x4F3F5420'u32
  check word(code, 20) == 0x0F305420'u32
  check word(code, 24) == 0x4F685420'u32
  check word(code, 28) == 0x6F0D0420'u32
  check word(code, 32) == 0x6F180420'u32
  check word(code, 36) == 0x6F300420'u32
  check word(code, 40) == 0x6F200420'u32
  check word(code, 44) == 0x6F3F0420'u32
  check word(code, 48) == 0x2F300420'u32
  check word(code, 52) == 0x6F580420'u32
  check word(code, 56) == 0xD65F03C0'u32

test "aarch64 ext":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    ext v0.b8, v1.b8, v2.b8, 0
    ext v0.b8, v1.b8, v2.b8, 7
    ext v0.b16, v1.b16, v2.b16, 0
    ext v0.b16, v1.b16, v2.b16, 4
    ext v0.b16, v1.b16, v2.b16, 15
    ret()
  let code = ops.finalize()
  check code.len == 6 * 4
  check word(code, 0) == 0x2E020020'u32
  check word(code, 4) == 0x2E023820'u32
  check word(code, 8) == 0x6E020020'u32
  check word(code, 12) == 0x6E022020'u32
  check word(code, 16) == 0x6E027820'u32
  check word(code, 20) == 0xD65F03C0'u32

test "aarch64 pmull/pmull2":
  # Goldens from llvm-mc -triple=aarch64 -mattr=+crypto. Bit 30 is
  # opcode (0 = low halves, 1 = high), never the Q bit.
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    pmull v0.q1, v1.d1, v2.d1
    pmull v3.q1, v4.d1, v5.d1
    pmull2 v0.q1, v1.d2, v2.d2
    pmull2 v3.q1, v4.d2, v5.d2
    ret()
  let code = ops.finalize()
  check code.len == 5 * 4
  check word(code, 0) == 0x0EE2E020'u32
  check word(code, 4) == 0x0EE5E083'u32
  check word(code, 8) == 0x4EE2E020'u32
  check word(code, 12) == 0x4EE5E083'u32
  check word(code, 16) == 0xD65F03C0'u32

test "aarch64 rev64":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    rev64 v0.b16, v1.b16
    rev64 v0.b8, v1.b8
    rev64 v0.h8, v1.h8
    rev64 v0.s4, v1.s4
    rev64 v5.b16, v7.b16
    rev64 v2.h8, v3.h8
    ret()
  let code = ops.finalize()
  check code.len == 7 * 4
  check word(code, 0) == 0x4E200820'u32
  check word(code, 4) == 0x0E200820'u32
  check word(code, 8) == 0x4E600820'u32
  check word(code, 12) == 0x4EA00820'u32
  check word(code, 16) == 0x4E2008E5'u32
  check word(code, 20) == 0x4E600862'u32
  check word(code, 24) == 0xD65F03C0'u32

test "aarch64 trn1":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    trn1 v0.d2, v1.d2, v2.d2
    trn1 v3.d2, v4.d2, v5.d2
    ret()
  let code = ops.finalize()
  check code.len == 3 * 4
  check word(code, 0) == 0x4EC22820'u32
  check word(code, 4) == 0x4EC52883'u32
  check word(code, 8) == 0xD65F03C0'u32

test "aarch64 SIMD loads and stores":
  var ops = initVecAssembler(0)
  dynasm ops:
    arch aarch64
    ldr q0, [x0]
    ldr q0, [x0, 16]
    str q1, [x0, 16], pre
    str q1, [x0], 16
    ldr s0, [x0, 4]
    str d1, [x0, 8]
    ldr d0, [x0, x1, lsl, 3]
    ldr b0, [x0]
    str h1, [x0, 2]
    ret()
  let code = ops.finalize()
  check word(code, 0) == 0x3DC00000'u32
  check word(code, 4) == 0x3DC00400'u32
  check word(code, 8) == 0x3C810C01'u32
  check word(code, 12) == 0x3C810401'u32
  check word(code, 16) == 0xBD400400'u32
  check word(code, 20) == 0xFD000401'u32
  check word(code, 24) == 0xFC617800'u32
  check word(code, 28) == 0x3D400000'u32
  check word(code, 32) == 0x7D000401'u32
  check word(code, 36) == 0xD65F03C0'u32

test "aarch64 float immediate helpers":
  check encodeFloatImm(0x3F800000'u32) == 0x70 # 1.0f
  check encodeFloatImm(0x40000000'u32) >= 0     # 2.0f
  check encodeFloatImm(0x3F800001'u32) < 0     # not encodable
  check encodeStretchedImm(0x00FF00FFFF00FF00'u64) == 0x5A
  check encodeStretchedImm(0x123456789ABCDEF'u64) < 0

when defined(arm64) or defined(aarch64):
  # Execution test: runs by default on AArch64 hardware with no
  # extra packages. The oracle is a plain scalar loop — every lane
  # is one correctly-rounded float32 addition, and the chosen inputs
  # have exactly representable sums (2.0, 0.0, 2.0, 12.5), so the
  # scalar result is bit-identical to the vector one. Everything
  # (assembler, registers, exec buffer) comes from the top
  # `import dynasm`.

  test "aarch64 JIT fadd executes correctly":
    proc buildFadd(): ExecutableBuffer =
      var a = newAssembler(akAarch64)
      dynasm a:
        arch aarch64
        ldr q0, [x0]
        ldr q1, [x1]
        fadd v2.s4, v0.s4, v1.s4
        str q2, [x2]
        ret()
      a.finalize()
    var buf = buildFadd()
    let f = cast[proc(a, b, c: pointer) {.cdecl.}](buf.ptrAt(
      AssemblyOffset(0)))
    var x = [1.5'f32, -2.0, 3.25, 4.5]
    var y = [0.5'f32, 2.0, -1.25, 8.0]
    var z = [0'f32, 0, 0, 0]
    f(addr x[0], addr y[0], addr z[0])
    var w = [0'f32, 0, 0, 0]
    for i in 0..3: w[i] = x[i] + y[i]
    check z == w
    buf.destroy()

  test "aarch64 JIT shl/ushr/orr/ext execute correctly":
    # ChaCha-shaped work: rotr32 via shl+ushr+orr on 4 lanes, then a
    # byte-lane rotate via ext. Scalar oracle per lane.
    proc buildRotr(): ExecutableBuffer =
      var a = newAssembler(akAarch64)
      dynasm a:
        arch aarch64
        ldr q0, [x0]
        `shl` v1.s4, v0.s4, 7
        ushr v2.s4, v0.s4, 25
        orr v1.b16, v1.b16, v2.b16
        ext v1.b16, v1.b16, v1.b16, 4
        str q1, [x1]
        ret()
      a.finalize()
    proc rotl32(x: uint32, n: int): uint32 =
      (x shl n) or (x shr (32 - n))
    var buf = buildRotr()
    let f = cast[proc(a, b: pointer) {.cdecl.}](buf.ptrAt(
      AssemblyOffset(0)))
    var x = [0x12345678'u32, 0xFFFFFFFF'u32, 0x00000001'u32,
      0x80000000'u32]
    var z = [0'u32, 0, 0, 0]
    f(addr x[0], addr z[0])
    # rotl(x, 7) per lane, then lanes rotated by one (ext #4).
    var w = [0'u32, 0, 0, 0]
    for i in 0..3: w[(i + 3) mod 4] = rotl32(x[i], 7)
    check z == w
    buf.destroy()

  test "aarch64 JIT pmull/rev64/trn1 execute correctly":
    # pmull/pmull2 Karatsuba halves vs a scalar carryless multiply;
    # rev64 byte reversal and trn1 low-half join vs byte oracles.
    proc buildCrypto(): ExecutableBuffer =
      var a = newAssembler(akAarch64)
      dynasm a:
        arch aarch64
        ldr q0, [x0]
        ldr q1, [x1]
        pmull v2.q1, v0.d1, v1.d1
        pmull2 v3.q1, v0.d2, v1.d2
        rev64 v4.b16, v0.b16
        trn1 v5.d2, v0.d2, v1.d2
        str q2, [x2]
        str q3, [x3]
        str q4, [x4]
        str q5, [x5]
        ret()
      a.finalize()
    func clmul(a, b: uint64): array[2, uint64] =
      var lo, hi: uint64
      for i in 0 ..< 64:
        if ((b shr i) and 1) != 0:
          if i == 0:
            lo = lo xor a
          else:
            lo = lo xor (a shl i)
            hi = hi xor (a shr (64 - i))
      [lo, hi]
    func rev64b(x: array[16, byte]): array[16, byte] =
      for lane in 0 ..< 2:
        for i in 0 ..< 8:
          result[lane * 8 + i] = x[lane * 8 + (7 - i)]
    var buf = buildCrypto()
    let f = cast[proc(a, b, p0, p1, p4, p5: pointer) {.cdecl.}](
      buf.ptrAt(AssemblyOffset(0)))
    var x = [0x0123456789ABCDEF'u64, 0xFEDCBA9876543210'u64]
    var y = [0x0F0F0F0F0F0F0F0F'u64, 0xF0F0F0F0F0F0F0F0'u64]
    var lo, hi, r4: array[2, uint64]
    var t5: array[2, uint64]
    f(addr x[0], addr y[0], addr lo[0], addr hi[0],
      addr r4[0], addr t5[0])
    check [lo[0], lo[1]] == clmul(x[0], y[0])
    check [hi[0], hi[1]] == clmul(x[1], y[1])
    var xb, yb: array[16, byte]
    copyMem(addr xb[0], addr x[0], 16)
    copyMem(addr yb[0], addr y[0], 16)
    var r4b: array[16, byte]
    copyMem(addr r4b[0], addr r4[0], 16)
    check r4b == rev64b(xb)
    var t5b: array[16, byte]
    copyMem(addr t5b[0], addr t5[0], 16)
    check t5b[0 ..< 8] == xb[0 ..< 8]
    check t5b[8 ..< 16] == yb[0 ..< 8]
    buf.destroy()
