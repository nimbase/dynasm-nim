## Core types for dynasm Nim port.
## Mirrors runtime/src/lib.rs AssemblyOffset, DynamicLabel, errors.

type
  AssemblyOffset* = distinct int
    ## Offset into assembling buffer in bytes.

  DynamicLabel* = distinct int
    ## ID for a dynamic label.

  ArchKind* = enum
    akX64
    akX86
    akAarch64

  LabelKindDesc* = enum
    lkLocal
    lkGlobal
    lkDynamic

  DynasmErrorKind* = enum
    dekCheckFailed
    dekDuplicateLabel
    dekUnknownLabel
    dekImpossibleRelocation

  DynasmError* = object of CatchableError
    kind*: DynasmErrorKind
    labelName*: string
    labelKind*: LabelKindDesc
    dynId*: int

proc `==`*(a, b: AssemblyOffset): bool {.borrow.}
proc `==`*(a, b: DynamicLabel): bool {.borrow.}
proc `$`*(o: AssemblyOffset): string = $int(o)
proc `$`*(d: DynamicLabel): string = "dyn" & $int(d)

when defined(nogc):
  # --mm:none builds must not allocate Nim-managed exception/string memory.
  # Runtime error paths use static slots and skip message expressions.
  var rawDynasmErrors: array[ord(high(DynasmErrorKind)) + 1, DynasmError]
  var rawValueErrors: array[4, ValueError]
  var rawIoErrors: array[4, IOError]

  proc rawDynasmError(kind: DynasmErrorKind, dynId: int): ref DynasmError =
    let idx = ord(kind)
    rawDynasmErrors[idx].kind = kind
    rawDynasmErrors[idx].dynId = dynId
    result = cast[ref DynasmError](addr rawDynasmErrors[idx])

  template checkFailed*(): ref DynasmError =
    rawDynasmError(dekCheckFailed, -1)

  template duplicateLabel*(name: untyped, k: LabelKindDesc,
      dynId = -1): ref DynasmError =
    rawDynasmError(dekDuplicateLabel, dynId)

  template unknownLabel*(name: untyped, k: LabelKindDesc,
      dynId = -1): ref DynasmError =
    rawDynasmError(dekUnknownLabel, dynId)

  template impossibleRelocation*(msg: untyped): ref DynasmError =
    rawDynasmError(dekImpossibleRelocation, -1)

  template valueError*(msg: untyped): ref ValueError =
    cast[ref ValueError](addr rawValueErrors[0])

  template ioError*(msg: untyped): ref IOError =
    cast[ref IOError](addr rawIoErrors[0])
else:
  proc checkFailed*(): ref DynasmError =
    result = newException(DynasmError, "check failed")
    result.kind = dekCheckFailed

  proc duplicateLabel*(name: string, k: LabelKindDesc,
      dynId = -1): ref DynasmError =
    result = newException(DynasmError, "duplicate label: " & name)
    result.kind = dekDuplicateLabel
    result.labelName = name
    result.labelKind = k
    result.dynId = dynId

  proc unknownLabel*(name: string, k: LabelKindDesc,
      dynId = -1): ref DynasmError =
    result = newException(DynasmError, "unknown label: " & name)
    result.kind = dekUnknownLabel
    result.labelName = name
    result.labelKind = k
    result.dynId = dynId

  proc impossibleRelocation*(msg: string): ref DynasmError =
    result = newException(DynasmError, "impossible relocation: " & msg)
    result.kind = dekImpossibleRelocation

  template valueError*(msg: untyped): ref ValueError =
    newException(ValueError, msg)

  template ioError*(msg: untyped): ref IOError =
    newException(IOError, msg)
