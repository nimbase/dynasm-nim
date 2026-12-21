## Label registry. Mirrors runtime/src/components.rs LabelRegistry.
##
## Runtime storage uses raw allocations so the assembler is usable under
## `--mm:none` without Nim GC memory.

import ./types

const
  LabelNameMax* = 64

type
  LabelName* = object
    ## Inline label name. Avoids managed string storage in the assembler.
    data*: array[LabelNameMax, char]
    len*: int

  StaticLabel* = object
    name*: LabelName
    version*: int  ## 0 = global, >=1 = local generation

  StaticEntry = object
    name: LabelName
    version: int
    offset: AssemblyOffset
    used: bool

  LocalEntry = object
    name: LabelName
    version: int
    used: bool

  DynamicEntry = object
    offset: AssemblyOffset
    defined: bool

  LabelRegistry* = object
    statics: ptr UncheckedArray[StaticEntry]
    staticLen: int
    staticCap: int
    locals: ptr UncheckedArray[LocalEntry]
    localLen: int
    localCap: int
    dynamics: ptr UncheckedArray[DynamicEntry]
    dynamicLen: int
    dynamicCap: int

proc initLabelName*(s: string): LabelName =
  result.len = min(s.len, LabelNameMax)
  for i in 0 ..< result.len:
    result.data[i] = s[i]

proc initLabelName*(s: cstring): LabelName =
  if s != nil:
    var i = 0
    while i < LabelNameMax and s[i] != '\0':
      result.data[i] = s[i]
      inc i
    result.len = i

proc labelNameEquals*(a, b: LabelName): bool {.inline.} =
  if a.len != b.len:
    return false
  for i in 0 ..< a.len:
    if a.data[i] != b.data[i]:
      return false
  true

proc hashLabelName*(n: LabelName): uint32 {.inline.} =
  var h = 2166136261'u32
  for i in 0 ..< n.len:
    h = (h xor uint32(uint8(n.data[i]))) * 16777619'u32
  h

when not defined(nogc):
  proc `$`*(n: LabelName): string =
    result = newString(n.len)
    for i in 0 ..< n.len:
      result[i] = n.data[i]

  proc getName*(l: StaticLabel): string =
    $l.name

proc isGlobal*(l: StaticLabel): bool = l.version == 0
proc isLocal*(l: StaticLabel): bool = l.version != 0

proc globalLabel*(name: LabelName): StaticLabel =
  StaticLabel(name: name, version: 0)

proc globalLabel*(name: string): StaticLabel =
  StaticLabel(name: initLabelName(name), version: 0)

proc globalLabel*(name: cstring): StaticLabel =
  StaticLabel(name: initLabelName(name), version: 0)

proc localLabel*(name: LabelName, version: int): StaticLabel =
  StaticLabel(name: name, version: version)

proc localLabel*(name: string, version: int): StaticLabel =
  StaticLabel(name: initLabelName(name), version: version)

proc localLabel*(name: cstring, version: int): StaticLabel =
  StaticLabel(name: initLabelName(name), version: version)

proc firstLocal*(name: LabelName): StaticLabel =
  StaticLabel(name: name, version: 1)

proc firstLocal*(name: string): StaticLabel =
  StaticLabel(name: initLabelName(name), version: 1)

proc firstLocal*(name: cstring): StaticLabel =
  StaticLabel(name: initLabelName(name), version: 1)

proc nextLocal*(l: StaticLabel): StaticLabel =
  if l.version == 0: l
  else: StaticLabel(name: l.name, version: l.version + 1)

proc initLabelRegistry*(): LabelRegistry =
  result = default(LabelRegistry)

proc destroyLabelRegistry*(r: var LabelRegistry) =
  if r.statics != nil:
    dealloc(cast[pointer](r.statics))
    r.statics = nil
  if r.locals != nil:
    dealloc(cast[pointer](r.locals))
    r.locals = nil
  if r.dynamics != nil:
    dealloc(cast[pointer](r.dynamics))
    r.dynamics = nil
  r.staticLen = 0
  r.staticCap = 0
  r.localLen = 0
  r.localCap = 0
  r.dynamicLen = 0
  r.dynamicCap = 0

proc clear*(r: var LabelRegistry) =
  destroyLabelRegistry(r)

proc hashKey(name: LabelName, version: int): uint32 {.inline.} =
  (hashLabelName(name) xor uint32(version)) * 16777619'u32

proc growStatics(r: var LabelRegistry) =
  let newCap = if r.staticCap == 0: 16 else: r.staticCap * 2
  let mem = alloc0(newCap * sizeof(StaticEntry))
  assert mem != nil
  let entries = cast[ptr UncheckedArray[StaticEntry]](mem)
  let mask = newCap - 1
  if r.statics != nil:
    for i in 0 ..< r.staticCap:
      let e = r.statics[i]
      if e.used:
        var idx = int(hashKey(e.name, e.version)) and mask
        while entries[idx].used:
          idx = (idx + 1) and mask
        entries[idx] = e
    dealloc(cast[pointer](r.statics))
  r.statics = entries
  r.staticCap = newCap

proc findStatic(r: LabelRegistry, name: LabelName, version: int):
    tuple[found: bool, idx: int] =
  if r.staticCap == 0:
    return (false, 0)
  let mask = r.staticCap - 1
  var idx = int(hashKey(name, version)) and mask
  for _ in 0 ..< r.staticCap:
    let e = r.statics[idx]
    if not e.used:
      return (false, idx)
    if e.version == version and labelNameEquals(e.name, name):
      return (true, idx)
    idx = (idx + 1) and mask
  (false, 0)

proc insertStatic(r: var LabelRegistry, name: LabelName, version: int,
    off: AssemblyOffset) =
  if (r.staticLen + 1) * 2 > r.staticCap:
    growStatics(r)
  let slot = findStatic(r, name, version)
  if slot.found:
    raise duplicateLabel("", lkLocal, version)
  r.statics[slot.idx].name = name
  r.statics[slot.idx].version = version
  r.statics[slot.idx].offset = off
  r.statics[slot.idx].used = true
  inc r.staticLen

proc growLocals(r: var LabelRegistry) =
  let newCap = if r.localCap == 0: 16 else: r.localCap * 2
  let mem = alloc0(newCap * sizeof(LocalEntry))
  assert mem != nil
  let entries = cast[ptr UncheckedArray[LocalEntry]](mem)
  let mask = newCap - 1
  if r.locals != nil:
    for i in 0 ..< r.localCap:
      let e = r.locals[i]
      if e.used:
        var idx = int(hashLabelName(e.name)) and mask
        while entries[idx].used:
          idx = (idx + 1) and mask
        entries[idx] = e
    dealloc(cast[pointer](r.locals))
  r.locals = entries
  r.localCap = newCap

proc findLocal(r: LabelRegistry, name: LabelName): tuple[found: bool, idx: int] =
  if r.localCap == 0:
    return (false, 0)
  let mask = r.localCap - 1
  var idx = int(hashLabelName(name)) and mask
  for _ in 0 ..< r.localCap:
    let e = r.locals[idx]
    if not e.used:
      return (false, idx)
    if labelNameEquals(e.name, name):
      return (true, idx)
    idx = (idx + 1) and mask
  (false, 0)

proc newDynamicLabel*(r: var LabelRegistry): DynamicLabel =
  if r.dynamicLen >= r.dynamicCap:
    let newCap = if r.dynamicCap == 0: 8 else: r.dynamicCap * 2
    let mem = if r.dynamics == nil:
      alloc0(newCap * sizeof(DynamicEntry))
    else:
      realloc(cast[pointer](r.dynamics), newCap * sizeof(DynamicEntry))
    assert mem != nil
    if r.dynamicCap > 0:
      zeroMem(cast[pointer](cast[int](mem) + r.dynamicCap * sizeof(DynamicEntry)),
        (newCap - r.dynamicCap) * sizeof(DynamicEntry))
    r.dynamics = cast[ptr UncheckedArray[DynamicEntry]](mem)
    r.dynamicCap = newCap
  let id = r.dynamicLen
  r.dynamics[id].defined = false
  inc r.dynamicLen
  DynamicLabel(id)

proc defineDynamic*(r: var LabelRegistry, id: DynamicLabel,
    off: AssemblyOffset) =
  let i = int(id)
  if i < 0 or i >= r.dynamicLen:
    raise unknownLabel("", lkDynamic, i)
  if r.dynamics[i].defined:
    raise duplicateLabel("", lkDynamic, i)
  r.dynamics[i].offset = off
  r.dynamics[i].defined = true

proc defineGlobal*(r: var LabelRegistry, name: LabelName, off: AssemblyOffset) =
  let slot = findStatic(r, name, 0)
  if slot.found:
    raise duplicateLabel("", lkGlobal)
  insertStatic(r, name, 0, off)

proc defineGlobal*(r: var LabelRegistry, name: string, off: AssemblyOffset) =
  r.defineGlobal(initLabelName(name), off)

proc defineLocal*(r: var LabelRegistry, name: LabelName, off: AssemblyOffset) =
  var gen = 1
  let slot = findLocal(r, name)
  if slot.found:
    gen = r.locals[slot.idx].version + 1
    r.locals[slot.idx].version = gen
  else:
    if (r.localLen + 1) * 2 > r.localCap:
      growLocals(r)
    let newSlot = findLocal(r, name)
    r.locals[newSlot.idx].name = name
    r.locals[newSlot.idx].version = gen
    r.locals[newSlot.idx].used = true
    inc r.localLen
  insertStatic(r, name, gen, off)

proc defineLocal*(r: var LabelRegistry, name: string, off: AssemblyOffset) =
  r.defineLocal(initLabelName(name), off)

proc placeLocalReference*(r: LabelRegistry, name: LabelName): tuple[
    found: bool, label: StaticLabel] =
  let slot = findLocal(r, name)
  if slot.found:
    (true, StaticLabel(name: name, version: r.locals[slot.idx].version))
  else:
    (false, StaticLabel(name: name, version: 0))

proc placeLocalReference*(r: LabelRegistry, name: string): tuple[
    found: bool, label: StaticLabel] =
  r.placeLocalReference(initLabelName(name))

proc resolveDynamic*(r: LabelRegistry, id: DynamicLabel): AssemblyOffset =
  let i = int(id)
  if i < 0 or i >= r.dynamicLen or not r.dynamics[i].defined:
    raise unknownLabel("", lkDynamic, i)
  r.dynamics[i].offset

proc resolveStatic*(r: LabelRegistry, label: StaticLabel): AssemblyOffset =
  let slot = findStatic(r, label.name, label.version)
  if not slot.found:
    if label.isGlobal:
      raise unknownLabel("", lkGlobal)
    else:
      raise unknownLabel("", lkLocal)
  r.statics[slot.idx].offset

proc makeLabelName*(prefix: string, n: int): LabelName =
  ## Build a label name from a literal prefix and an integer without
  ## allocating a temporary string. Used by no-GC JIT compilers.
  result = initLabelName(prefix)
  var buf: array[24, char]
  var count = 0
  var x = n
  if x == 0:
    buf[0] = '0'
    count = 1
  else:
    if x < 0:
      buf[0] = '-'
      count = 1
      x = -x
    var digits: array[20, char]
    var dc = 0
    while x > 0 and dc < digits.len:
      digits[dc] = char(ord('0') + (x mod 10))
      inc dc
      x = x div 10
    while dc > 0 and count < buf.len:
      dec dc
      buf[count] = digits[dc]
      inc count
  var pos = result.len
  var i = 0
  while i < count and pos < LabelNameMax:
    result.data[pos] = buf[i]
    inc pos
    inc i
  result.len = pos
