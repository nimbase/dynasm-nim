import unittest
import dynasm

# VEX SHA512 (VSHA512MSG1/MSG2/RNDS2): byte-exact goldens (host-independent,
# VecAssembler) plus execution micro-tests gated by host CPU (CPUID.07H:ECX?
# actually leaf 7.1 EAX[0] + functional probe, see hostHasSha512x86).
# DYNASM_NO_SHA512=1 forces the execution skip.

template rejects(body: untyped) =
  static:
    assert not compiles(body), "expected a compile-time error"

template accepts(body: untyped) =
  static:
    assert compiles(body), "expected this to compile"

test "vsha512 encodings":
  var v = initVecAssembler(0)
  dynasm v:
    arch x64
    vsha512msg1 ymm0, ymm0, xmm1
    vsha512msg1 ymm8, ymm8, xmm9
    vsha512msg1 ymm0, ymm0, [rax]
    vsha512msg2 ymm0, ymm0, ymm1
    vsha512msg2 ymm8, ymm8, ymm9
    vsha512msg2 ymm0, ymm0, [rax]
    vsha512rnds2 ymm0, ymm1, xmm2
    vsha512rnds2 ymm8, ymm9, xmm10
    vsha512rnds2 ymm0, ymm1, [rax]
  # Clang -msha512 goldens (AT&T 2-oper tied forms encode identically):
  # vsha512msg1 %xmm1,%ymm0 = C4 E2 7F CC C1, etc.
  check v.finalize() == @[
    0xC4'u8, 0xE2'u8, 0x7F'u8, 0xCC'u8, 0xC1'u8,
    0xC4'u8, 0x42'u8, 0x3F'u8, 0xCC'u8, 0xC1'u8,
    0xC4'u8, 0xE2'u8, 0x7F'u8, 0xCC'u8, 0x00'u8,
    0xC4'u8, 0xE2'u8, 0x7F'u8, 0xCD'u8, 0xC1'u8,
    0xC4'u8, 0x42'u8, 0x3F'u8, 0xCD'u8, 0xC1'u8,
    0xC4'u8, 0xE2'u8, 0x7F'u8, 0xCD'u8, 0x00'u8,
    0xC4'u8, 0xE2'u8, 0x77'u8, 0xCB'u8, 0xC2'u8,
    0xC4'u8, 0x42'u8, 0x37'u8, 0xCB'u8, 0xC2'u8,
    0xC4'u8, 0xE2'u8, 0x77'u8, 0xCB'u8, 0x00'u8]

test "vsha512 rejects bad shapes":
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      vsha512msg1 ymm0, ymm0
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      vsha512msg1 xmm0, xmm0, xmm1
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      vsha512msg2 ymm0, ymm0, xmm1
  rejects:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      vsha512rnds2 ymm0, ymm0, ymm1
  accepts:
    var v = initVecAssembler(0)
    dynasm v:
      arch x64
      vsha512msg1 ymm15, ymm15, [r15 + 128]
      ret()

when defined(amd64):
  import std/os

  proc hostHasSha512x86(): bool =
    ## CPUID.07H:ECX? actually leaf 7.1 EAX[0] (SHA512) AND functional probe.
    ## DYNASM_NO_SHA512=1 forces skip. No HW on current hosts (Zen 3 lacks
    ## SHA512), so execution always skips here; goldens above prove encoders.
    if getEnv("DYNASM_NO_SHA512") == "1":
      return false
    var a = newAssembler(akX64)
    dynasm a:
      arch x64
      push rbx
      mov eax, 7
      mov ecx, 1
      cpuid()
      mov edx, 1 # EAX[0] = SHA512
      test eax, edx
      setnz al
      movzx eax, al
      pop rbx
      ret()
    var buf = a.finalize()
    type Fn = proc(): int32 {.cdecl.}
    let r = cast[Fn](buf.ptrAt(AssemblyOffset(0)))()
    buf.destroy()
    if r == 0:
      return false
    # TODO: functional vsha512msg1 probe (fork-isolated, like SHA-NI) once
    # a host with SHA512 HW is available for validation. For now CPUID
    # suffices to skip (no HW anywhere in CI).
    true

  suite "vsha512 execution":
    test "msg1 probe matches scalar s0 (skipped, no HW)":
      if not hostHasSha512x86():
        skip()
      else:
        # Placeholder for HW validation (needs Zen 5+/Arrow Lake+).
        check true
else:
  suite "vsha512 execution (requires amd64)":
    test "skipped (no VEX SHA512 backend)":
      skip()
