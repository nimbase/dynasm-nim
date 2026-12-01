# mandel — integer Mandelbrot escape count with `imul`.
#
# Run with:
#   nim r examples/mandel.nim
#
# JIT signature (SysV AMD64): mandel(cx, cy: int64): int64.
# Inputs are fixed-point with scale 256 (so cx=-512 means -2.0).
# Uses `imul` for x*x / y*y / x*y plus `shr` to rescale, and
# returns the iteration count (max 64).

import dynasm
import benchutil

const
  Scale = 256'i64
  MaxIter = 64'i64
  Escape = 4 * Scale # (x*x + y*y stay scaled by Scale)

type MandelFn = proc(cx, cy: int64): int64 {.cdecl.}

proc buildMandel*(): ExecutableBuffer =
  when defined(arm64) or defined(aarch64):
    var a = newAssembler(akAarch64)
    dynasm a:
      arch aarch64
      # Args: first slots (AAPCS64: X0, X1). No calls inside, so
      # caller-saved temporaries need no preservation (the x64 push
      # only exists for Win64's non-volatile RSI).
      alias cx, x0
      alias cy, x1
      # x11 = cx, x12 = cy, x9 = x, x10 = y, x13 = iter
      mov x11, cx
      mov x12, cy
      mov x9, xzr
      mov x10, xzr
      mov x13, xzr
      label loop
      cmp x13, 64
      b.ge fwd("done")
      # x2 = (x*x) >> 8, y2 = (y*y) >> 8
      mul x14, x9, x9
      lsr x14, x14, 8
      mul x15, x10, x10
      lsr x15, x15, 8
      # if x2 + y2 > 4*Scale, escape
      add x16, x14, x15
      cmp x16, 1024
      b.gt fwd("done")
      # y = ((x*y) >> 7) + cy   (2*x*y scaled; x*y is signed,
      # so this must be arithmetic: asr, not lsr)
      mul x16, x9, x10
      asr x16, x16, 7
      add x10, x16, x12
      # x = x2 - y2 + cx
      sub x14, x14, x15
      add x9, x14, x11
      add x13, x13, 1
      b bwd("loop")
      label done
      mov x0, x13
      ret()
    a.finalize()
  else:
    var a = newAssembler(akX64)
    dynasm a:
      arch x64
      # Args: first slots (System V: RDI, RSI / Win64: RCX, RDX).
      alias a1, rdi, rcx
      alias a2, rsi, rdx
      # RSI is scratch below but non-volatile on Win64: preserve it.
      push rsi
      # r8 = cx, r9 = cy, r10 = x, r11 = y, rcx = iter
      mov r8, a1
      mov r9, a2
      `xor` r10, r10
      `xor` r11, r11
      `xor` ecx, ecx
      label loop
      cmp rcx, 64
      jge fwd("done")
      # x2 = (x*x) >> 8, y2 = (y*y) >> 8
      mov rax, r10
      imul rax, r10
      `shr` rax, 8
      mov rdx, r11
      imul rdx, r11
      `shr` rdx, 8
      # if x2 + y2 > 4*Scale, escape
      mov rsi, rax
      add rsi, rdx
      cmp rsi, 1024
      jg fwd("done")
      # y = ((x*y) >> 7) + cy   (2*x*y scaled; x*y is signed,
      # so this must be arithmetic: sar, not shr)
      mov rsi, r10
      imul rsi, r11
      `sar` rsi, 7
      add rsi, r9
      # x = x2 - y2 + cx
      sub rax, rdx
      add rax, r8
      mov r10, rax
      mov r11, rsi
      add rcx, 1
      jmp bwd("loop")
      label done
      mov rax, rcx
      pop rsi
      ret()
    a.finalize()

proc mandelRef(cx, cy: int64): int64 =
  var x = 0'i64
  var y = 0'i64
  var i = 0'i64
  while i < MaxIter:
    let x2 = (x * x) shr 8
    let y2 = (y * y) shr 8
    if x2 + y2 > Escape: break
    let xy = (x * y) shr 7
    x = x2 - y2 + cx
    y = xy + cy
    inc i
  i

when isMainModule:
  let bt0 = getMonoTime()
  var buf = buildMandel()
  echo "assembled ", buf.len, " bytes in ", shortDur(getMonoTime() - bt0)
  let mandel = cast[MandelFn](buf.ptrAt(AssemblyOffset(0)))
  for (cx, cy) in [(-512'i64, 0'i64), (0, 0), (256, 0), (-128, 256)]:
    assert mandel(cx, cy) == mandelRef(cx, cy),
      "mismatch at " & $cx & "," & $cy
  # tiny ascii render of the set; doubles as a full-grid
  # differential (a 4-point check once missed a shr-vs-sar bug that
  # only shows away from the axes).
  for py in 0..<12:
    var line = ""
    for px in 0..<32:
      let cx = -512 + px * 32
      let cy = -256 + py * 42
      doAssert mandel(cx, cy) == mandelRef(cx, cy)
      line.add(if mandel(cx, cy) == MaxIter: '#' else: '.')
    echo line
  let iters = benchIters(200_000)
  var acc = 0'i64
  let t0 = getMonoTime()
  let c0 = cpuTime()
  for _ in 0..<iters:
    acc += mandel(0, 0)
  let rep = benchReport(getMonoTime() - t0, cpuTime() - c0, iters)
  assert acc == mandelRef(0, 0) * iters
  echo "mandel(0,0) x", iters, " iters: ", rep
  buf.destroy()
