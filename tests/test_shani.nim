import unittest
import std/os
import std/random
import dynasm

# SHA-NI (SHA256RNDS2/MSG1/MSG2): byte-exact goldens (host-independent,
# VecAssembler) plus execution micro-tests gated by host CPU (SHA-NI
# via cpuid.07H:EBX[29], not just arch: like AES-NI/PCLMULQDQ it is not
# guaranteed on amd64). DYNASM_NO_SHA_NI=1 forces the execution skip on
# hosts that advertise the bit but fault on execution (broken VMs).

template rejects(body: untyped) =
  static:
    assert not compiles(body), "expected a compile-time error"

template accepts(body: untyped) =
  static:
    assert compiles(body), "expected this to compile"

test "sha-ni encodings":
  var v = initVecAssembler(0)
  dynasm v:
    arch x64
    sha256rnds2 xmm0, xmm1
    sha256rnds2 xmm8, xmm9
    sha256rnds2 xmm0, [rax]
    sha256msg1 xmm0, xmm1
    sha256msg1 xmm1, [rbx + rcx*8 + 16]
    sha256msg2 xmm0, xmm1
    sha256msg2 xmm0, [rax]
  # Plain 0F 38 CB/CC/CD (no prefix, no VEX): byte-identical to what
  # clang emits, and the only form that executes.
  check v.finalize() == @[0x0F'u8, 0x38'u8, 0xCB'u8, 0xC1'u8,
    0x45'u8, 0x0F'u8, 0x38'u8, 0xCB'u8, 0xC1'u8,
    0x0F'u8, 0x38'u8, 0xCB'u8, 0x00'u8,
    0x0F'u8, 0x38'u8, 0xCC'u8, 0xC1'u8,
    0x0F'u8, 0x38'u8, 0xCC'u8, 0x4C'u8, 0xCB'u8, 0x10'u8,
    0x0F'u8, 0x38'u8, 0xCD'u8, 0xC1'u8,
    0x0F'u8, 0x38'u8, 0xCD'u8, 0x00'u8]

test "sha-ni rejects bad shapes":
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      sha256rnds2 xmm0
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      sha256msg1 [rax], xmm0
  accepts:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      sha256msg2 xmm15, [r15 + 128]
      ret()

when defined(amd64):
  func rotr32(x: uint32, n: int): uint32 {.inline.} =
    (x shr n) or (x shl (32 - n))

  func sSig0(x: uint32): uint32 {.inline.} =
    rotr32(x, 7) xor rotr32(x, 18) xor (x shr 3)

  func sSig1(x: uint32): uint32 {.inline.} =
    rotr32(x, 17) xor rotr32(x, 19) xor (x shr 10)

  proc probeShaNi(): bool =
    ## Executes one `sha256msg1` and checks the result. Faults on hosts
    ## that advertise SHA-NI but cannot execute it, so it must run in an
    ## isolated process (see `hostHasShaNi`).
    var aa: array[4, uint32] = [1'u32, 2'u32, 3'u32, 4'u32]
    var bb: array[4, uint32] = [0'u32, 0'u32, 0'u32, 5'u32]
    var oo: array[4, uint32]
    var a = newAssembler(akX64)
    dynasm a:
      arch x64
      alias aptr, rdi, rcx
      alias bptr, rsi, rdx
      alias outptr, rdx, r8
      movdqu xmm0, [aptr]
      movdqu xmm1, [bptr]
      sha256msg1 xmm0, xmm1
      movdqu [outptr], xmm0
      ret()
    var buf = a.finalize()
    type Fn = proc(a, b, o: pointer) {.cdecl.}
    cast[Fn](buf.ptrAt(AssemblyOffset(0)))(
      addr aa[0], addr bb[0], addr oo[0])
    buf.destroy()
    oo[0] == aa[0] + sSig0(aa[1]) and
      oo[1] == aa[1] + sSig0(aa[2]) and
      oo[2] == aa[2] + sSig0(aa[3]) and
      oo[3] == aa[3] + sSig0(bb[0])

  when defined(posix):
    import std/posix

    proc posixExit(code: cint) {.importc: "_exit", header: "<unistd.h>".}

    proc probeIsolated(): bool =
      ## Fork a child for the probe: a SIGILL there means the instruction
      ## is unusable in this environment (some VM fleets advertise SHA-NI
      ## via CPUID but fault on it; GitHub's ubuntu-latest pool also
      ## misexecutes MULX). The child reports one byte.
      var fds: array[2, cint]
      if pipe(fds) != 0:
        return false
      let pid = fork()
      if pid < 0:
        discard close(fds[0])
        discard close(fds[1])
        return false
      if pid == 0:
        discard close(fds[0])
        discard signal(SIGILL, SIG_DFL)
        discard signal(SIGSEGV, SIG_DFL)
        var b = if probeShaNi(): '1' else: '0'
        discard write(fds[1], addr b, 1)
        posixExit(0)
      discard close(fds[1])
      var b = '0'
      let n = read(fds[0], addr b, 1)
      discard close(fds[0])
      var status: cint
      discard waitpid(pid, status, 0)
      n == 1 and b == '1'

  elif defined(windows):
    # No fork: catch the fault with a vectored exception handler and
    # longjmp back to the probe site (one-shot, handler removed after).
    type
      CJmpBuf {.importc: "jmp_buf", header: "<setjmp.h>", bycopy.} = object
      ExcRecord {.importc: "EXCEPTION_RECORD", header: "<windows.h>",
                   bycopy.} = object
        code {.importc: "ExceptionCode".}: uint32
      ExcPointers {.importc: "EXCEPTION_POINTERS", header: "<windows.h>",
                     bycopy.} = object
        rec {.importc: "ExceptionRecord".}: ptr ExcRecord

    const
      EXCEPTION_ACCESS_VIOLATION = 0xC0000005'u32
      EXCEPTION_ILLEGAL_INSTRUCTION = 0xC000001D'u32

    # NOTE: the env params are `pointer`, not `var CJmpBuf`: C's
    # jmp_buf is itself an array type, so `&buf` is a pointer-to-array
    # (MinGW: `_JBTYPE(*)[16]`), which newer gcc rejects against the
    # decayed `_JBTYPE*` parameter. `void*` converts implicitly and
    # carries the same address value, so the generated call is
    # identical but typechecks everywhere.
    proc cSetjmp(env: pointer): cint
        {.importc: "setjmp", header: "<setjmp.h>".}
    proc cLongjmp(env: pointer, val: cint)
        {.importc: "longjmp", header: "<setjmp.h>".}
    proc addVeh(first: uint32, h: pointer): pointer
        {.importc: "AddVectoredExceptionHandler", stdcall,
          dynlib: "kernel32.dll".}
    proc removeVeh(h: pointer): uint32
        {.importc: "RemoveVectoredExceptionHandler", stdcall,
          dynlib: "kernel32.dll".}

    var
      gProbeEnv: CJmpBuf
      gProbeArmed: bool

    proc probeHandler(info: ptr ExcPointers): cint {.stdcall.} =
      if gProbeArmed and info != nil and info.rec != nil and
          info.rec.code in [EXCEPTION_ILLEGAL_INSTRUCTION,
                            EXCEPTION_ACCESS_VIOLATION]:
        gProbeArmed = false
        cLongjmp(addr gProbeEnv, 1)
      0

    proc probeIsolated(): bool =
      let h = addVeh(1, cast[pointer](probeHandler))
      if h == nil:
        return false
      gProbeArmed = true
      if cSetjmp(addr gProbeEnv) == 0:
        result = probeShaNi()
      else:
        result = false
      gProbeArmed = false
      discard removeVeh(h)

  else:
    proc probeIsolated(): bool = true # no isolation: trust CPUID

  proc hostHasShaNi(): bool =
    ## CPUID.07H:EBX[29] AND a functional probe in a child process.
    ## DYNASM_NO_SHA_NI=1 forces the skip.
    if getEnv("DYNASM_NO_SHA_NI") == "1":
      return false
    var a = newAssembler(akX64)
    dynasm a:
      arch x64
      push rbx
      mov eax, 7
      `xor` ecx, ecx
      cpuid()
      mov edx, 536870912 # 1 shl 29
      test ebx, edx
      setnz al
      movzx eax, al
      pop rbx
      ret()
    var buf = a.finalize()
    type Fn = proc(): int32 {.cdecl.}
    let f = cast[Fn](buf.ptrAt(AssemblyOffset(0)))
    let r = f()
    buf.destroy()
    if r == 0:
      return false
    probeIsolated()

  proc schedule4(blk: array[16, uint32]): array[4, uint32] =
    ## Scalar w16..w19 (FIPS 180-4 §6.2.2) from the w0..w15 block.
    var w: array[64, uint32]
    for i in 0 ..< 16: w[i] = blk[i]
    for j in 16 ..< 64:
      w[j] = w[j - 16] + sSig0(w[j - 15]) + w[j - 7] + sSig1(w[j - 2])
    [w[16], w[17], w[18], w[19]]

  proc jitSchedule4(w: array[16, uint32]): array[4, uint32] =
    ## One schedule group via MSG1/MSG2: V4 from V0..V3.
    ## T = MSG1(V0, V1); U = T + P with the shifted window
    ## P = [V3[0], V2[3], V2[2], V2[1]] (2x pshufb + por, masks from
    ## the constant pool); V4 = MSG2(U, V3).
    var a = newAssembler(akX64)
    var words = w
    var output: array[4, uint32]
    dynasm a:
      arch x64
      alias wptr, rdi, rcx
      alias outptr, rsi, rdx
      movdqu xmm0, [wptr]
      movdqu xmm1, [wptr + 16]
      movdqu xmm2, [wptr + 32]
      movdqu xmm3, [wptr + 48]
      movdqa xmm4, xmm0
      sha256msg1 xmm4, xmm1
      movdqa xmm5, xmm2
      pshufb xmm5, [glob("shaniM1")]
      movdqa xmm6, xmm3
      pshufb xmm6, [glob("shaniM2")]
      por xmm5, xmm6
      paddd xmm4, xmm5
      sha256msg2 xmm4, xmm3
      movdqu [outptr], xmm4
      ret()
      # Constant pool after the code (never executed into).
      global shaniM1
      u8 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        0xFF, 0xFF, 0xFF, 0xFF
      global shaniM2
      u8 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xFF, 0xFF, 0, 1, 2, 3
    var buf = a.finalize()
    type Fn = proc(a, b: pointer) {.cdecl.}
    cast[Fn](buf.ptrAt(AssemblyOffset(0)))(
      addr words[0], addr output[0])
    buf.destroy()
    output

  proc round2(state: array[8, uint32],
              wk0, wk1: uint32): array[8, uint32] =
    ## Scalar two FIPS rounds (oracle for one RNDS2).
    var a = state[0]; var b = state[1]
    var c = state[2]; var d = state[3]
    var e = state[4]; var f = state[5]
    var g = state[6]; var h = state[7]
    for wk in [wk0, wk1]:
      let s1 = rotr32(e, 6) xor rotr32(e, 11) xor rotr32(e, 25)
      let ch = (e and f) xor ((not e) and g)
      let t1 = h + s1 + ch + wk
      let s0 = rotr32(a, 2) xor rotr32(a, 13) xor rotr32(a, 22)
      let maj = (a and b) xor (a and c) xor (b and c)
      let t2 = s0 + maj
      h = g; g = f; f = e; e = d + t1
      d = c; c = b; b = a; a = t1 + t2
    [a, b, c, d, e, f, g, h]

  proc jitRound2(abef, cdgh: array[4, uint32],
                 wk: array[4, uint32]): array[8, uint32] =
    ## One RNDS2: (A,B,E,F) in, (C,D,G,H) in, WK in XMM0 low;
    ## returns full state (A,B,C,D,E,F,G,H) after 2 rounds.
    var a = newAssembler(akX64)
    var ab = abef
    var cd = cdgh
    var w = wk
    dynasm a:
      arch x64
      alias abptr, rdi, rcx
      alias cdptr, rsi, rdx
      alias wkptr, rdx, r8
      movdqu xmm1, [abptr]
      movdqu xmm2, [cdptr]
      movdqu xmm0, [wkptr]
      sha256rnds2 xmm2, xmm1
      movdqu [abptr], xmm2
      movdqu [cdptr], xmm1
      ret()
    var buf = a.finalize()
    type Fn = proc(a, b, c: pointer) {.cdecl.}
    cast[Fn](buf.ptrAt(AssemblyOffset(0)))(
      addr ab[0], addr cd[0], addr w[0])
    buf.destroy()
    # ab lane3..0 = (A2,B2,E2,F2); cd unchanged = old (A,B,E,F).
    [ab[3], ab[2], cd[3], cd[2], ab[1], ab[0], cd[1], cd[0]]

  suite "sha-ni execution":
    test "schedule group matches scalar":
      if not hostHasShaNi() or getEnv("DYNASM_NO_SHA_NI") == "1":
        skip()
      else:
        randomize(0x5A41)
        for _ in 0 ..< 8:
          var w: array[16, uint32]
          for i in 0 ..< 16:
            w[i] = uint32(rand(int.high))
          check jitSchedule4(w) == schedule4(w)

    test "two rounds match scalar":
      if not hostHasShaNi() or getEnv("DYNASM_NO_SHA_NI") == "1":
        skip()
      else:
        randomize(0x2E02)
        for _ in 0 ..< 8:
          var st: array[8, uint32]
          for i in 0 ..< 8:
            st[i] = uint32(rand(int.high))
          var wk: array[4, uint32]
          for i in 0 ..< 4:
            wk[i] = uint32(rand(int.high))
          # Lanes (3..0) must read (A,B,E,F) / (C,D,G,H): memory
          # order is reversed (lane0 = lowest address).
          let abef = [st[5], st[4], st[1], st[0]]
          let cdgh = [st[7], st[6], st[3], st[2]]
          check jitRound2(abef, cdgh, wk) ==
            round2(st, wk[0], wk[1])
else:
  suite "sha-ni execution (requires amd64)":
    test "skipped (no SHA-NI backend)":
      skip()
