## Assemblers: SimpleAssembler, VecAssembler, Assembler (JIT).
## Mirrors runtime/src/lib.rs + components.rs (SimpleRelocation plus
## AArch64 arch-specific relocations).

import ./types
import ./relocations
import ./labels
import ./exec

# --------------------------------------------------------------------------
# PatchLoc
# --------------------------------------------------------------------------

type
  PatchLoc* = object
    location*: int      ## absolute offset just past the patched field
    fieldOffset*: int   ## bytes backwards to field start
    refOffset*: int     ## bytes backwards to reference point (usually end)
    relocation*: SimpleRelocation
    targetOffset*: int

proc newPatchLoc*(location, targetOffset, fieldOffset, refOffset: int,
    r: SimpleRelocation): PatchLoc =
  PatchLoc(location: location, targetOffset: targetOffset,
    fieldOffset: fieldOffset, refOffset: refOffset, relocation: r)

proc fieldStart*(loc: PatchLoc, bufOffset: int): int =
  loc.location - bufOffset - loc.fieldOffset

proc patchRange*(loc: PatchLoc, bufOffset: int): tuple[start, len: int] =
  (loc.fieldStart(bufOffset), relSize(loc.relocation.size))

proc relocValue*(loc: PatchLoc, target, bufAddr: int): int64 =
  let base =
    case loc.relocation.kind
    of rkRelative:
      target - (loc.location - loc.refOffset)
    of rkRelToAbs:
      target - (loc.location - loc.refOffset) - bufAddr
    of rkAbsToRel:
      target + bufAddr
    of rkAbsolute:
      target
  int64(base + loc.targetOffset)

proc patchAtRaw(loc: PatchLoc, buf: ptr UncheckedArray[byte], bufLen,
    bufOffset, bufAddr, target: int) =
  let (start, len) = loc.patchRange(bufOffset)
  assert start >= 0 and start + len <= bufLen
  let v = loc.relocValue(target, bufAddr)
  var tmp: array[8, byte]
  for i in 0..<len:
    tmp[i] = buf[start + i]
  if not loc.relocation.writeValue(tmp.toOpenArray(0, len - 1), v):
    raise impossibleRelocation("value out of range")
  for i in 0..<len:
    buf[start + i] = tmp[i]

proc patchAt*(loc: PatchLoc, buf: var openArray[byte], bufOffset: int,
    bufAddr, target: int) =
  let (start, len) = loc.patchRange(bufOffset)
  assert start >= 0 and start + len <= buf.len
  let v = loc.relocValue(target, bufAddr)
  # Stack scratch (max reloc size is 8): avoids a heap `newSeq`
  # per patched relocation on the hot assembly path.
  var tmp: array[8, byte]
  for i in 0..<len:
    tmp[i] = buf[start + i]
  if not loc.relocation.writeValue(tmp.toOpenArray(0, len - 1), v):
    raise impossibleRelocation("value out of range")
  for i in 0..<len:
    buf[start + i] = tmp[i]

proc adjustAtRaw(loc: PatchLoc, buf: ptr UncheckedArray[byte], bufLen,
    bufOffset, adjustment: int) =
  case loc.relocation.kind
  of rkRelative, rkAbsolute:
    return
  of rkRelToAbs, rkAbsToRel:
    let (start, len) = loc.patchRange(bufOffset)
    assert start >= 0 and start + len <= bufLen
    var tmp: array[8, byte]
    for i in 0..<len:
      tmp[i] = buf[start + i]
    let cur = loc.relocation.readValue(tmp.toOpenArray(0, len - 1))
    let nv =
      if loc.relocation.kind == rkRelToAbs: cur - int64(adjustment)
      else: cur + int64(adjustment)
    if not loc.relocation.writeValue(tmp.toOpenArray(0, len - 1), nv):
      raise impossibleRelocation("managed adjust out of range")
    for i in 0..<len:
      buf[start + i] = tmp[i]

proc adjustAt*(loc: PatchLoc, buf: var openArray[byte], bufOffset: int,
    adjustment: int) =
  case loc.relocation.kind
  of rkRelative, rkAbsolute:
    return
  of rkRelToAbs, rkAbsToRel:
    let (start, len) = loc.patchRange(bufOffset)
    var tmp: array[8, byte]
    for i in 0..<len:
      tmp[i] = buf[start + i]
    let cur = loc.relocation.readValue(tmp.toOpenArray(0, len - 1))
    let nv =
      if loc.relocation.kind == rkRelToAbs: cur - int64(adjustment)
      else: cur + int64(adjustment)
    if not loc.relocation.writeValue(tmp.toOpenArray(0, len - 1), nv):
      raise impossibleRelocation("managed adjust out of range")
    for i in 0..<len:
      buf[start + i] = tmp[i]

proc needsAdjustment*(loc: PatchLoc): bool =
  loc.relocation.kind == rkRelToAbs or loc.relocation.kind == rkAbsToRel

# --------------------------------------------------------------------------
# Raw byte buffer / raw array helpers (no Nim GC memory)
# --------------------------------------------------------------------------

type
  RawBytes = object
    data: ptr UncheckedArray[byte]
    len: int
    cap: int

  RawArray[T] = object
    data: ptr UncheckedArray[T]
    len: int
    cap: int

proc freeRaw(b: var RawBytes) =
  if b.data != nil:
    dealloc(cast[pointer](b.data))
    b.data = nil
  b.len = 0
  b.cap = 0

proc ensureCap(b: var RawBytes, need: int) =
  if need <= b.cap:
    return
  var newCap = if b.cap == 0: 64 else: b.cap
  while newCap < need:
    newCap *= 2
  let mem = if b.data == nil:
    alloc0(newCap)
  else:
    realloc(cast[pointer](b.data), newCap)
  assert mem != nil
  if b.cap == 0:
    zeroMem(mem, newCap)
  else:
    zeroMem(cast[pointer](cast[int](mem) + b.cap), newCap - b.cap)
  b.data = cast[ptr UncheckedArray[byte]](mem)
  b.cap = newCap

proc addRaw(b: var RawBytes, v: byte) {.inline.} =
  ensureCap(b, b.len + 1)
  b.data[b.len] = v
  inc b.len

proc addRawBytes(b: var RawBytes, src: ptr UncheckedArray[byte], n: int) =
  if n <= 0:
    return
  ensureCap(b, b.len + n)
  copyMem(cast[pointer](cast[int](b.data) + b.len),
    cast[pointer](src), n)
  b.len += n

proc freeRaw[T](a: var RawArray[T]) =
  if a.data != nil:
    dealloc(cast[pointer](a.data))
    a.data = nil
  a.len = 0
  a.cap = 0

proc ensureCap[T](a: var RawArray[T], need: int) =
  if need <= a.cap:
    return
  var newCap = if a.cap == 0: 8 else: a.cap
  while newCap < need:
    newCap *= 2
  let mem = if a.data == nil:
    alloc0(newCap * sizeof(T))
  else:
    realloc(cast[pointer](a.data), newCap * sizeof(T))
  assert mem != nil
  if a.cap == 0:
    zeroMem(mem, newCap * sizeof(T))
  else:
    zeroMem(cast[pointer](cast[int](mem) + a.cap * sizeof(T)),
      (newCap - a.cap) * sizeof(T))
  a.data = cast[ptr UncheckedArray[T]](mem)
  a.cap = newCap

proc addRaw[T](a: var RawArray[T], v: T) {.inline.} =
  ensureCap(a, a.len + 1)
  a.data[a.len] = v
  inc a.len

proc clearRaw[T](a: var RawArray[T]) =
  a.len = 0

# --------------------------------------------------------------------------
# SimpleAssembler (managed byte seq convenience API)
# --------------------------------------------------------------------------

type
  SimpleAssembler* = object
    ops*: seq[byte]

proc initSimpleAssembler*(): SimpleAssembler = SimpleAssembler(ops: @[])

proc offset*(a: SimpleAssembler): AssemblyOffset =
  AssemblyOffset(a.ops.len)

proc push*(a: var SimpleAssembler, b: byte) = a.ops.add(b)
proc pushI8*(a: var SimpleAssembler, v: int8) = a.ops.add(cast[byte](v))
proc pushI16*(a: var SimpleAssembler, v: int16) =
  let u = cast[uint16](v)
  a.ops.add(byte(u and 0xFF)); a.ops.add(byte((u shr 8) and 0xFF))
proc pushI32*(a: var SimpleAssembler, v: int32) =
  let u = cast[uint32](v)
  a.ops.add(byte(u and 0xFF))
  a.ops.add(byte((u shr 8) and 0xFF))
  a.ops.add(byte((u shr 16) and 0xFF))
  a.ops.add(byte((u shr 24) and 0xFF))
proc pushI64*(a: var SimpleAssembler, v: int64) =
  let u = cast[uint64](v)
  a.ops.add(byte(u and 0xFF))
  a.ops.add(byte((u shr 8) and 0xFF))
  a.ops.add(byte((u shr 16) and 0xFF))
  a.ops.add(byte((u shr 24) and 0xFF))
  a.ops.add(byte((u shr 32) and 0xFF))
  a.ops.add(byte((u shr 40) and 0xFF))
  a.ops.add(byte((u shr 48) and 0xFF))
  a.ops.add(byte((u shr 56) and 0xFF))
proc pushU16*(a: var SimpleAssembler, v: uint16) =
  a.ops.add(byte(v and 0xFF)); a.ops.add(byte((v shr 8) and 0xFF))
proc pushU32*(a: var SimpleAssembler, v: uint32) =
  a.ops.add(byte(v and 0xFF))
  a.ops.add(byte((v shr 8) and 0xFF))
  a.ops.add(byte((v shr 16) and 0xFF))
  a.ops.add(byte((v shr 24) and 0xFF))
proc pushU64*(a: var SimpleAssembler, v: uint64) =
  a.ops.add(byte(v and 0xFF))
  a.ops.add(byte((v shr 8) and 0xFF))
  a.ops.add(byte((v shr 16) and 0xFF))
  a.ops.add(byte((v shr 24) and 0xFF))
  a.ops.add(byte((v shr 32) and 0xFF))
  a.ops.add(byte((v shr 40) and 0xFF))
  a.ops.add(byte((v shr 48) and 0xFF))
  a.ops.add(byte((v shr 56) and 0xFF))

proc align*(a: var SimpleAssembler, alignment: int, with: byte = 0x90) =
  if alignment <= 1: return
  let m = a.ops.len mod alignment
  if m != 0:
    for _ in m..<alignment: a.push(with)

proc extendBytes*(a: var SimpleAssembler, data: openArray[byte]) =
  a.ops.add(data)

proc finalize*(a: SimpleAssembler): seq[byte] = a.ops

# --------------------------------------------------------------------------
# VecAssembler (in-memory byte vector API)
# --------------------------------------------------------------------------

type
  VecAssembler* = object
    ops*: seq[byte]
    baseAddr*: int
    labels*: LabelRegistry
    staticTargets*: seq[tuple[loc: PatchLoc, label: StaticLabel]]
    dynamicTargets*: seq[tuple[loc: PatchLoc, id: DynamicLabel]]
    error*: ref DynasmError

proc initVecAssembler*(baseAddr: int = 0): VecAssembler =
  VecAssembler(ops: @[], baseAddr: baseAddr,
    labels: initLabelRegistry(), staticTargets: @[], dynamicTargets: @[])

proc offset*(a: VecAssembler): AssemblyOffset =
  AssemblyOffset(a.ops.len)

proc push*(a: var VecAssembler, b: byte) = a.ops.add(b)
proc pushI8*(a: var VecAssembler, v: int8) = a.ops.add(cast[byte](v))
proc pushI16*(a: var VecAssembler, v: int16) =
  let u = cast[uint16](v)
  a.ops.add(byte(u and 0xFF)); a.ops.add(byte((u shr 8) and 0xFF))
proc pushI32*(a: var VecAssembler, v: int32) =
  let u = cast[uint32](v)
  a.ops.add(byte(u and 0xFF))
  a.ops.add(byte((u shr 8) and 0xFF))
  a.ops.add(byte((u shr 16) and 0xFF))
  a.ops.add(byte((u shr 24) and 0xFF))
proc pushI64*(a: var VecAssembler, v: int64) =
  let u = cast[uint64](v)
  a.ops.add(byte(u and 0xFF))
  a.ops.add(byte((u shr 8) and 0xFF))
  a.ops.add(byte((u shr 16) and 0xFF))
  a.ops.add(byte((u shr 24) and 0xFF))
  a.ops.add(byte((u shr 32) and 0xFF))
  a.ops.add(byte((u shr 40) and 0xFF))
  a.ops.add(byte((u shr 48) and 0xFF))
  a.ops.add(byte((u shr 56) and 0xFF))
proc pushU16*(a: var VecAssembler, v: uint16) =
  a.ops.add(byte(v and 0xFF)); a.ops.add(byte((v shr 8) and 0xFF))
proc pushU32*(a: var VecAssembler, v: uint32) =
  a.ops.add(byte(v and 0xFF))
  a.ops.add(byte((v shr 8) and 0xFF))
  a.ops.add(byte((v shr 16) and 0xFF))
  a.ops.add(byte((v shr 24) and 0xFF))
proc pushU64*(a: var VecAssembler, v: uint64) =
  a.ops.add(byte(v and 0xFF))
  a.ops.add(byte((v shr 8) and 0xFF))
  a.ops.add(byte((v shr 16) and 0xFF))
  a.ops.add(byte((v shr 24) and 0xFF))
  a.ops.add(byte((v shr 32) and 0xFF))
  a.ops.add(byte((v shr 40) and 0xFF))
  a.ops.add(byte((v shr 48) and 0xFF))
  a.ops.add(byte((v shr 56) and 0xFF))

proc align*(a: var VecAssembler, alignment: int, with: byte = 0x90) =
  if alignment <= 1: return
  let m = a.ops.len mod alignment
  if m != 0:
    for _ in m..<alignment: a.push(with)

proc extendBytes*(a: var VecAssembler, data: openArray[byte]) =
  a.ops.add(data)

proc newDynamicLabel*(a: var VecAssembler): DynamicLabel =
  a.labels.newDynamicLabel()

proc localLabel*(a: var VecAssembler, name: LabelName) =
  a.labels.defineLocal(name, a.offset())

proc localLabel*(a: var VecAssembler, name: string) =
  a.localLabel(initLabelName(name))

proc globalLabel*(a: var VecAssembler, name: LabelName) =
  try:
    a.labels.defineGlobal(name, a.offset())
  except DynasmError as e:
    a.error = e

proc globalLabel*(a: var VecAssembler, name: string) =
  a.globalLabel(initLabelName(name))

proc dynamicLabel*(a: var VecAssembler, id: DynamicLabel) =
  try:
    a.labels.defineDynamic(id, a.offset())
  except DynasmError as e:
    a.error = e

proc forwardReloc*(a: var VecAssembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = a.labels.placeLocalReference(name)
  let lbl =
    if pl.found: pl.label.nextLocal()
    else: firstLocal(name)
  a.staticTargets.add((newPatchLoc(loc, targetOffset, fieldOffset,
    refOffset, r), lbl))

proc forwardReloc*(a: var VecAssembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.forwardReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc backwardReloc*(a: var VecAssembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = a.labels.placeLocalReference(name)
  if not pl.found:
    a.error = unknownLabel("", lkLocal)
    return
  a.staticTargets.add((newPatchLoc(loc, targetOffset, fieldOffset,
    refOffset, r), pl.label))

proc backwardReloc*(a: var VecAssembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.backwardReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc globalReloc*(a: var VecAssembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  a.staticTargets.add((newPatchLoc(loc, targetOffset, fieldOffset,
    refOffset, r), globalLabel(name)))

proc globalReloc*(a: var VecAssembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.globalReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc dynamicReloc*(a: var VecAssembler, id: DynamicLabel, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  a.dynamicTargets.add((newPatchLoc(loc, targetOffset, fieldOffset,
    refOffset, r), id))

proc valueReloc*(a: var VecAssembler, value: int, fieldOffset, refOffset: int,
    enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = newPatchLoc(loc, 0, fieldOffset, refOffset, r)
  try:
    pl.patchAt(a.ops, 0, a.baseAddr, value)
  except DynasmError as e:
    a.error = e

proc commit*(a: var VecAssembler) =
  if a.error != nil:
    let e = a.error
    a.error = nil
    raise e
  let statics = a.staticTargets
  a.staticTargets = @[]
  for (loc, lbl) in statics:
    let target = int(a.labels.resolveStatic(lbl))
    try:
      loc.patchAt(a.ops, 0, a.baseAddr, target)
    except DynasmError:
      raise impossibleRelocation("static")
  let dyns = a.dynamicTargets
  a.dynamicTargets = @[]
  for (loc, id) in dyns:
    let target = int(a.labels.resolveDynamic(id))
    try:
      loc.patchAt(a.ops, 0, a.baseAddr, target)
    except DynasmError:
      raise impossibleRelocation("dynamic")

proc finalize*(a: var VecAssembler): seq[byte] =
  a.commit()
  result = a.ops
  destroyLabelRegistry(a.labels)

# --------------------------------------------------------------------------
# Assembler (full JIT, executable memory, raw/no-GC internal storage)
# --------------------------------------------------------------------------

type
  StaticTarget = object
    loc: PatchLoc
    label: StaticLabel

  DynamicTarget = object
    loc: PatchLoc
    id: DynamicLabel

  ManagedEntry = object
    offset: int
    loc: PatchLoc

  Assembler* = object
    staging: RawBytes
    committed: RawBytes
    labels*: LabelRegistry
    staticTargets: RawArray[StaticTarget]
    dynamicTargets: RawArray[DynamicTarget]
    managed: RawArray[ManagedEntry]
    error*: ref DynasmError
    execBuf*: ExecutableBuffer
    arch*: ArchKind

proc execAddr*(a: Assembler): int =
  if a.execBuf.mem == nil: 0 else: cast[int](a.execBuf.mem)

proc initAssembler*(arch: ArchKind = akX64,
    initialSize: int = DefaultPageSize): Assembler =
  result = default(Assembler)
  result.labels = initLabelRegistry()
  result.arch = arch
  result.execBuf = newExecutableBuffer(initialSize)

proc newAssembler*(arch: ArchKind = akX64): Assembler =
  initAssembler(arch)

proc destroy*(a: var Assembler) =
  ## Release assembler-owned buffers. Safe after `finalize` or `commit`.
  freeRaw(a.staging)
  freeRaw(a.committed)
  freeRaw(a.staticTargets)
  freeRaw(a.dynamicTargets)
  freeRaw(a.managed)
  destroyLabelRegistry(a.labels)

proc offset*(a: Assembler): AssemblyOffset =
  AssemblyOffset(a.committed.len + a.staging.len)

proc push*(a: var Assembler, b: byte) = a.staging.addRaw(b)
proc pushI8*(a: var Assembler, v: int8) = a.staging.addRaw(cast[byte](v))
proc pushI16*(a: var Assembler, v: int16) =
  let u = cast[uint16](v)
  a.staging.addRaw(byte(u and 0xFF)); a.staging.addRaw(byte((u shr 8) and 0xFF))
proc pushI32*(a: var Assembler, v: int32) =
  let u = cast[uint32](v)
  a.staging.addRaw(byte(u and 0xFF))
  a.staging.addRaw(byte((u shr 8) and 0xFF))
  a.staging.addRaw(byte((u shr 16) and 0xFF))
  a.staging.addRaw(byte((u shr 24) and 0xFF))
proc pushI64*(a: var Assembler, v: int64) =
  let u = cast[uint64](v)
  a.staging.addRaw(byte(u and 0xFF))
  a.staging.addRaw(byte((u shr 8) and 0xFF))
  a.staging.addRaw(byte((u shr 16) and 0xFF))
  a.staging.addRaw(byte((u shr 24) and 0xFF))
  a.staging.addRaw(byte((u shr 32) and 0xFF))
  a.staging.addRaw(byte((u shr 40) and 0xFF))
  a.staging.addRaw(byte((u shr 48) and 0xFF))
  a.staging.addRaw(byte((u shr 56) and 0xFF))
proc pushU16*(a: var Assembler, v: uint16) =
  a.staging.addRaw(byte(v and 0xFF)); a.staging.addRaw(byte((v shr 8) and 0xFF))
proc pushU32*(a: var Assembler, v: uint32) =
  a.staging.addRaw(byte(v and 0xFF))
  a.staging.addRaw(byte((v shr 8) and 0xFF))
  a.staging.addRaw(byte((v shr 16) and 0xFF))
  a.staging.addRaw(byte((v shr 24) and 0xFF))
proc pushU64*(a: var Assembler, v: uint64) =
  a.staging.addRaw(byte(v and 0xFF))
  a.staging.addRaw(byte((v shr 8) and 0xFF))
  a.staging.addRaw(byte((v shr 16) and 0xFF))
  a.staging.addRaw(byte((v shr 24) and 0xFF))
  a.staging.addRaw(byte((v shr 32) and 0xFF))
  a.staging.addRaw(byte((v shr 40) and 0xFF))
  a.staging.addRaw(byte((v shr 48) and 0xFF))
  a.staging.addRaw(byte((v shr 56) and 0xFF))

proc align*(a: var Assembler, alignment: int, with: byte = 0x90) =
  if alignment <= 1: return
  var m = int(a.offset()) mod alignment
  while m != 0:
    a.push(with)
    m = int(a.offset()) mod alignment

proc extendBytes*(a: var Assembler, data: openArray[byte]) =
  for b in data:
    a.staging.addRaw(b)

proc newDynamicLabel*(a: var Assembler): DynamicLabel =
  a.labels.newDynamicLabel()

proc localLabel*(a: var Assembler, name: LabelName) =
  try:
    a.labels.defineLocal(name, a.offset())
  except DynasmError as e:
    a.error = e

proc localLabel*(a: var Assembler, name: string) =
  a.localLabel(initLabelName(name))

proc localLabel*(a: var Assembler, name: cstring) =
  a.localLabel(initLabelName(name))

proc globalLabel*(a: var Assembler, name: LabelName) =
  try:
    a.labels.defineGlobal(name, a.offset())
  except DynasmError as e:
    a.error = e

proc globalLabel*(a: var Assembler, name: string) =
  a.globalLabel(initLabelName(name))

proc globalLabel*(a: var Assembler, name: cstring) =
  a.globalLabel(initLabelName(name))

proc dynamicLabel*(a: var Assembler, id: DynamicLabel) =
  try:
    a.labels.defineDynamic(id, a.offset())
  except DynasmError as e:
    a.error = e

proc forwardReloc*(a: var Assembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = a.labels.placeLocalReference(name)
  let lbl =
    if pl.found: pl.label.nextLocal()
    else: firstLocal(name)
  a.staticTargets.addRaw(StaticTarget(
    loc: newPatchLoc(loc, targetOffset, fieldOffset, refOffset, r),
    label: lbl))

proc forwardReloc*(a: var Assembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.forwardReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc backwardReloc*(a: var Assembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = a.labels.placeLocalReference(name)
  if not pl.found:
    a.error = unknownLabel("", lkLocal)
    return
  a.staticTargets.addRaw(StaticTarget(
    loc: newPatchLoc(loc, targetOffset, fieldOffset, refOffset, r),
    label: pl.label))

proc backwardReloc*(a: var Assembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.backwardReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc globalReloc*(a: var Assembler, name: LabelName, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  a.staticTargets.addRaw(StaticTarget(
    loc: newPatchLoc(loc, targetOffset, fieldOffset, refOffset, r),
    label: globalLabel(name)))

proc globalReloc*(a: var Assembler, name: string, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  a.globalReloc(initLabelName(name), targetOffset, fieldOffset, refOffset, enc)

proc dynamicReloc*(a: var Assembler, id: DynamicLabel, targetOffset: int,
    fieldOffset, refOffset: int, enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  a.dynamicTargets.addRaw(DynamicTarget(
    loc: newPatchLoc(loc, targetOffset, fieldOffset, refOffset, r),
    id: id))

proc setManaged(a: var Assembler, offset: int, loc: PatchLoc) =
  for i in 0 ..< a.managed.len:
    if a.managed.data[i].offset == offset:
      a.managed.data[i].loc = loc
      return
  a.managed.addRaw(ManagedEntry(offset: offset, loc: loc))

proc valueReloc*(a: var Assembler, value: int, fieldOffset, refOffset: int,
    enc: uint8) =
  let r = fromEncoding(enc)
  let loc = int(a.offset())
  let pl = newPatchLoc(loc, 0, fieldOffset, refOffset, r)
  let bufOff = a.committed.len
  try:
    pl.patchAtRaw(a.staging.data, a.staging.len, bufOff, a.execAddr, value)
  except DynasmError as e:
    a.error = e
    return
  if pl.needsAdjustment:
    setManaged(a, loc - pl.fieldOffset, pl)

proc encodeRelocs*(a: var Assembler) =
  if a.error != nil:
    let e = a.error
    a.error = nil
    raise e
  let bufOff = a.committed.len
  let bufAddr = a.execAddr
  for i in 0 ..< a.staticTargets.len:
    let loc = a.staticTargets.data[i].loc
    let lbl = a.staticTargets.data[i].label
    let target = int(a.labels.resolveStatic(lbl))
    try:
      loc.patchAtRaw(a.staging.data, a.staging.len, bufOff, bufAddr, target)
    except DynasmError:
      raise impossibleRelocation("static")
    if loc.needsAdjustment:
      setManaged(a, loc.location - loc.fieldOffset, loc)
  clearRaw(a.staticTargets)
  for i in 0 ..< a.dynamicTargets.len:
    let loc = a.dynamicTargets.data[i].loc
    let id = a.dynamicTargets.data[i].id
    let target = int(a.labels.resolveDynamic(id))
    try:
      loc.patchAtRaw(a.staging.data, a.staging.len, bufOff, bufAddr, target)
    except DynasmError:
      raise impossibleRelocation("dynamic")
    if loc.needsAdjustment:
      setManaged(a, loc.location - loc.fieldOffset, loc)
  clearRaw(a.dynamicTargets)

proc ensureExecCapacity*(a: var Assembler, need: int) =
  if need <= a.execBuf.mappedSize: return
  var newSize = max(a.execBuf.mappedSize, 4096)
  while newSize < need:
    newSize *= 2
  let oldAddr = a.execAddr
  let (nm, _) = allocWritable(newSize)
  # Open the JIT write gate before copying: a previous commit may
  # have left it closed (Apple Silicon; no-op elsewhere).
  makeWritable(nm, newSize)
  let newAddr = cast[int](nm)
  let delta = newAddr - oldAddr
  if delta != 0 and a.managed.len > 0 and a.committed.len > 0:
    # Adjust the committed copy once, then mirror it into the new
    # mapping: same result as adjusting both, with one pass.
    for i in 0 ..< a.managed.len:
      var loc = a.managed.data[i].loc
      loc.adjustAtRaw(a.committed.data, a.committed.len, 0, delta)
  if a.committed.len > 0:
    copyMem(nm, a.committed.data, a.committed.len)
  freeMapping(a.execBuf.mem, a.execBuf.mappedSize)
  makeExecutableNoFlush(nm, newSize)
  if a.committed.len > 0:
    flushCache(nm, a.committed.len)
  a.execBuf.mem = nm
  a.execBuf.mappedSize = newSize

proc commit*(a: var Assembler) =
  a.encodeRelocs()
  let newEnd = a.committed.len + a.staging.len
  a.ensureExecCapacity(max(newEnd, 1))
  makeWritable(a.execBuf.mem, a.execBuf.mappedSize)
  if a.staging.len > 0:
    copyMem(cast[pointer](cast[int](a.execBuf.mem) + a.committed.len),
      a.staging.data, a.staging.len)
  makeExecutableNoFlush(a.execBuf.mem, a.execBuf.mappedSize)
  if a.staging.len > 0:
    flushCache(cast[pointer](cast[int](a.execBuf.mem) + a.committed.len),
      a.staging.len)
  if a.staging.len > 0:
    a.committed.addRawBytes(a.staging.data, a.staging.len)
    a.staging.len = 0
  a.execBuf.length = a.committed.len
  if a.error != nil:
    let e = a.error
    a.error = nil
    raise e

proc finalize*(a: var Assembler): ExecutableBuffer =
  a.commit()
  # transfer ownership: copy struct, clear source to avoid double free
  result = a.execBuf
  a.execBuf = ExecutableBuffer(mem: nil, mappedSize: 0, length: 0)
  freeRaw(a.staging)
  freeRaw(a.committed)
  freeRaw(a.staticTargets)
  freeRaw(a.dynamicTargets)
  freeRaw(a.managed)
  destroyLabelRegistry(a.labels)

proc readerPtr*(a: Assembler, off: AssemblyOffset): pointer =
  assert a.execBuf.mem != nil
  cast[pointer](cast[int](a.execBuf.mem) + int(off))

when not defined(nogc):
  proc committedBytes*(a: Assembler): seq[byte] =
    result = newSeq[byte](a.committed.len + a.staging.len)
    if a.committed.len > 0:
      copyMem(addr result[0], a.committed.data, a.committed.len)
    if a.staging.len > 0:
      copyMem(addr result[a.committed.len], a.staging.data, a.staging.len)
