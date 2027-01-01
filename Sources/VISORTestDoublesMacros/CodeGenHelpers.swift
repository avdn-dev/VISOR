//
//  CodeGenHelpers.swift
//  VISOR
//
//  Extracted from SharedExtensions.swift
//

import SwiftParser
import SwiftSyntax
import VISORMacroSupport

// MARK: - Default Value Helper

/// Returns a sensible default literal for known Swift types, or `nil` for custom types.
/// Used by generated stubs and spies to initialise generated properties.
func defaultValue(for type: String) -> String? {
  let trimmed = storageValueType(from: type)
  guard let type = parsedType(from: trimmed) else { return nil }

  if type.is(OptionalTypeSyntax.self) { return "nil" }
  if type.is(ArrayTypeSyntax.self) { return "[]" }
  if type.is(DictionaryTypeSyntax.self) { return "[:]" }
  if let tuple = type.as(TupleTypeSyntax.self), tuple.elements.isEmpty {
    return "()"
  }

  guard let nominal = type.nominalIdentity else { return nil }
  let expectedModule: String
  let expectedArgumentCount: Int
  let value: String

  switch nominal.name {
  case "Optional":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 1, "nil")

  case "Bool":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 0, "false")

  case "Int", "Int8", "Int16", "Int32", "Int64",
       "UInt", "UInt8", "UInt16", "UInt32", "UInt64":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 0, "0")

  case "Float", "Double":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 0, "0.0")

  case "CGFloat":
    (expectedModule, expectedArgumentCount, value) =
      ("CoreGraphics", 0, "0.0")

  case "Decimal":
    (expectedModule, expectedArgumentCount, value) = ("Foundation", 0, "0")

  case "String":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 0, "\"\"")

  case "Data":
    (expectedModule, expectedArgumentCount, value) =
      ("Foundation", 0, "Data()")

  case "Array":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 1, "[]")

  case "Dictionary":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 2, "[:]")

  case "Set":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 1, "[]")

  case "Void":
    (expectedModule, expectedArgumentCount, value) = ("Swift", 0, "()")

  case "AsyncStream":
    (expectedModule, expectedArgumentCount, value) =
      ("_Concurrency", 1, "AsyncStream { $0.finish() }")

  default:
    return nil
  }

  guard nominal.genericArgumentCount == expectedArgumentCount else {
    return nil
  }
  guard nominal.module == nil || nominal.module == expectedModule else {
    return nil
  }
  return value
}

private func parsedType(from spelling: String) -> TypeSyntax? {
  let source = Parser.parse(source: "typealias _VISORValue = \(spelling)")
  guard
    !source.hasError,
    source.statements.count == 1,
    let declaration = source.statements.first?.item.as(
      TypeAliasDeclSyntax.self
    )
  else {
    return nil
  }
  return declaration.initializer.value
}

extension TypeSyntax {
  fileprivate var nominalIdentity: (
    module: String?,
    name: String,
    genericArgumentCount: Int,
  )? {
    if let identifier = self.as(IdentifierTypeSyntax.self) {
      return (
        nil,
        identifier.name.text,
        identifier.genericArgumentClause?.arguments.count ?? 0,
      )
    }
    guard
      let member = self.as(MemberTypeSyntax.self),
      let base = member.baseType.as(IdentifierTypeSyntax.self),
      base.genericArgumentClause == nil
    else {
      return nil
    }
    return (
      base.name.text,
      member.name.text,
      member.genericArgumentClause?.arguments.count ?? 0,
    )
  }
}

func returnDefaultValue(for method: ProtocolMethodInfo) -> String? {
  guard let returnType = method.returnType else { return nil }
  return method.defaultReturnExpression ?? defaultValue(for: returnType)
}

func methodReferencesGenericParameters(_ method: ProtocolMethodInfo, in type: String?) -> Bool {
  !genericParameterNamesReferenced(by: method, in: type).isEmpty
}

func genericParameterNamesReferenced(
  by method: ProtocolMethodInfo,
  in type: String?,
) -> [String] {
  guard let type, !method.genericParameterNames.isEmpty else { return [] }
  return method.genericParameterNames.filter { genericName in
    type.containsTypeIdentifier(genericName)
  }
}

func methodSignatureReferencesGenericParameters(_ method: ProtocolMethodInfo) -> Bool {
  if methodReferencesGenericParameters(method, in: method.returnType) { return true }
  if methodReferencesGenericParameters(method, in: method.throwsEffect.explicitErrorType) { return true }
  return method.parameters.contains { methodReferencesGenericParameters(method, in: $0.type) }
}

// MARK: - TestDoubleIsolation

enum TestDoubleIsolation: Equatable, Sendable {
  case mainActor
  case nonisolated
  case unannotated
}

// MARK: - Unknown Type Detection

/// Returns `true` when any property or method return type has no known default and would
/// produce an IUO property or an optional return-value variable.
func hasUnknownTypeDefaults(
  properties: [ProtocolPropertyInfo],
  methods: [ProtocolMethodInfo],
  isolation: TestDoubleIsolation = .unannotated,
) -> Bool {
  for prop in properties where prop.defaultValueExpression == nil {
    if defaultValue(for: prop.type) == nil { return true }
  }
  for method in methods where method.defaultReturnExpression == nil {
    if method.canForwardRethrowingBodyResult(enclosingIsolation: isolation) { continue }
    if let rt = method.returnType, defaultValue(for: rt) == nil { return true }
  }
  return false
}

// MARK: - Method Name Disambiguation

/// Computes unique property-name prefixes for each method in the list.
/// Methods with unique base names keep their original name as prefix.
/// Methods that share a base name are disambiguated by appending camelCased parameter labels.
///
/// Example: `func load(byId:)` and `func load(matching:)` produce `loadById` and `loadMatching`.
/// For unlabelled parameters (`_`), the parameter type name is used (stripped of punctuation)
/// so generated names depend only on the public API surface.
///
/// If labels alone still collide (same name and labels, different return types),
/// the return type is appended: `loadIdReturningItem` vs `loadIdReturningItems`.
func uniqueMethodPrefixes(for methods: [ProtocolMethodInfo]) -> [String] {
  var nameCounts = [String: Int]()
  for m in methods { nameCounts[m.name, default: 0] += 1 }

  // Phase 1: disambiguate by parameter labels
  var prefixes = methods.map { method -> String in
    guard nameCounts[method.name, default: 0] > 1 else { return method.name }
    let suffix = method.parameters.map { param in
      if let label = param.externalLabelComponent {
        return label.capitalisedFirst
      }
      return param.type.filter(\.isLetter).capitalisedFirst
    }.joined()
    return suffix.isEmpty ? method.name : "\(method.name)\(suffix)"
  }

  // Phase 2: if prefixes still collide, append return type.
  var prefixCounts = [String: Int]()
  for p in prefixes { prefixCounts[p, default: 0] += 1 }

  for (i, prefix) in prefixes.enumerated() where prefixCounts[prefix, default: 0] > 1 {
    let retSuffix = methods[i].returnType?.filter(\.isLetter) ?? "Void"
    prefixes[i] = "\(prefix)Returning\(retSuffix)"
  }

  // Phase 3: overloads can share labels and return types while differing by
  // parameter type. Include every parameter type before using an ordinal.
  prefixCounts = [:]
  for p in prefixes { prefixCounts[p, default: 0] += 1 }
  for (i, prefix) in prefixes.enumerated() where prefixCounts[prefix, default: 0] > 1 {
    let parameterSuffix = methods[i].parameters
      .map { $0.type.filter(\.isLetter).capitalisedFirst }
      .joined()
    prefixes[i] = "\(prefix)With\(parameterSuffix.isEmpty ? "NoArguments" : parameterSuffix)"
  }

  // Type spellings can still collapse after punctuation is removed (for
  // example `Int` and `[Int]`). A source-order ordinal is deterministic and
  // guarantees a unique final generated API.
  prefixCounts = [:]
  for p in prefixes { prefixCounts[p, default: 0] += 1 }
  var prefixOrdinals = [String: Int]()
  for index in prefixes.indices where prefixCounts[prefixes[index], default: 0] > 1 {
    let prefix = prefixes[index]
    prefixOrdinals[prefix, default: 0] += 1
    prefixes[index] = "\(prefix)Overload\(prefixOrdinals[prefix, default: 0])"
  }

  return prefixes
}

// MARK: - MethodFallbackStyle

enum MethodFallbackStyle {
  case expression
  case explicitReturn
}

func generateFallbackBodyLines(
  method: ProtocolMethodInfo,
  returnStorageName: String?,
  style: MethodFallbackStyle,
  isolation: TestDoubleIsolation = .unannotated,
) -> [String] {
  if method.isRethrowing {
    if let forwardingCall = method.rethrowingBodyForwardingCall(enclosingIsolation: isolation) {
      if method.returnType != nil {
        return ["    return \(forwardingCall)"]
      }
      return ["    \(forwardingCall)"]
    }

    if method.returnType != nil {
      return ["    fatalError(\"No generated default for \(method.name)(); provide a manual implementation for this method\")"]
    }

    return []
  }

  if
    methodReferencesGenericParameters(method, in: method.returnType)
    || methodReferencesGenericParameters(method, in: method.throwsEffect.explicitErrorType)
  {
    return ["    fatalError(\"No generated default for \(method.name)(); provide a manual implementation for this method\")"]
  }

  if method.isThrowing {
    guard let returnStorageName else {
      return ["    fatalError(\"No generated default for \(method.name)(); provide a manual implementation for this method\")"]
    }
    if method.returnType != nil {
      let needsGuard = returnDefaultValue(for: method) == nil
      if needsGuard {
        return [
          "    guard let result = \(returnStorageName) else { fatalError(\"Configure \(returnStorageName) before calling \(method.name)()\") }",
          "    return try result.get()",
        ]
      }

      switch style {
      case .expression:
        return ["    try \(returnStorageName).get()"]
      case .explicitReturn:
        return ["    return try \(returnStorageName).get()"]
      }
    }

    return ["    try \(returnStorageName).get()"]
  }

  if method.returnType != nil {
    guard let returnStorageName else {
      return ["    fatalError(\"No generated default for \(method.name)(); provide a manual implementation for this method\")"]
    }
    let needsGuard = returnDefaultValue(for: method) == nil
    if needsGuard {
      return [
        "    guard let value = \(returnStorageName) else { fatalError(\"Configure \(returnStorageName) before calling \(method.name)()\") }",
        "    return value",
      ]
    }

    switch style {
    case .expression:
      return ["    \(returnStorageName)"]
    case .explicitReturn:
      return ["    return \(returnStorageName)"]
    }
  }

  return []
}

// MARK: - Implementation Closure Helpers

func supportsImplementationClosure(for method: ProtocolMethodInfo) -> Bool {
  !method.isRethrowing && !methodSignatureReferencesGenericParameters(method)
}

/// Strips top-level parameter-only function attributes (`@escaping`, `@autoclosure`) from a type string.
/// Used when a parameter's type is placed inside a nested implementation closure
/// where those parameter attributes are not valid or alter forwarding semantics.
func stripEscaping(from typeString: String) -> String {
  stripTopLevelTypeModifiers(
    from: typeString,
    removingAttributes: ["escaping", "autoclosure"],
    removingSpecifiers: [],
  )
}

/// Strips the top-level `inout` specifier from a type string.
/// Used for enum associated values and storage properties where `inout` is invalid.
func stripInout(from typeString: String) -> String {
  stripTopLevelTypeModifiers(
    from: typeString,
    removingAttributes: [],
    removingSpecifiers: ["inout"],
  )
}

/// Returns a type spelling that can be used for stored values.
///
/// Parameter ownership, isolation, and parameter-only attributes are valid on function
/// parameters or results, but not on stored properties or enum associated values.
/// Function-type attributes such as `@Sendable` remain part of the stored type.
func storageValueType(from typeString: String) -> String {
  stripTopLevelTypeModifiers(
    from: typeString,
    removingAttributes: ["escaping", "autoclosure"],
    removingSpecifiers: ["inout", "sending", "borrowing", "consuming", "isolated"],
  )
}

// MARK: - StorageSnapshotStrategy

enum StorageSnapshotStrategy: Equatable, Sendable {
  case none
  case copy
  case consume
}

func storageSnapshotStrategy(for typeString: String) -> StorageSnapshotStrategy {
  guard let parsed = parsedParameterType(from: typeString) else { return .none }
  let specifiers = unwrapOuterTypeWrappers(parsed).specifiers
  if specifiers.contains("sending") || specifiers.contains("consuming") {
    return .consume
  }
  if specifiers.contains("borrowing") || specifiers.contains("isolated") {
    return .copy
  }
  return .none
}

/// Returns `true` when `typeString` is a top-level function type.
func isFunctionType(_ typeString: String) -> Bool {
  guard let parsed = parsedParameterType(from: typeString) else { return false }
  return unwrapOuterTypeWrappers(parsed).base.is(FunctionTypeSyntax.self)
}

/// Returns `true` when `typeString` contains any function type at top level or nested.
func containsFunctionType(_ typeString: String) -> Bool {
  guard let parsed = parsedParameterType(from: typeString) else { return false }
  let finder = FunctionTypeFinder(viewMode: .sourceAccurate)
  finder.walk(parsed)
  return finder.found
}

func isEscapingFunctionType(_ typeString: String) -> Bool {
  guard let parsed = parsedParameterType(from: typeString) else { return false }
  let unwrapped = unwrapOuterTypeWrappers(parsed)
  guard unwrapped.base.is(FunctionTypeSyntax.self) else { return false }
  return unwrapped.attributes.contains {
    $0.attributeName.trimmedDescription == "escaping"
  }
}

func isNonEscapingFunctionType(_ typeString: String) -> Bool {
  isFunctionType(typeString) && !isEscapingFunctionType(typeString)
}

func spyStorageType(for param: ParameterInfo, method: ProtocolMethodInfo) -> String? {
  let strippedType = storageValueType(from: param.type)
  guard !isNonEscapingFunctionType(param.type) else { return nil }
  return methodReferencesGenericParameters(method, in: strippedType) ? "Any" : strippedType
}

// MARK: - Method Signature Helper

func buildMethodSignature(_ method: ProtocolMethodInfo, access: String = "") -> String {
  let params = method.parameters.map { param in
    if let label = param.externalLabel {
      if label == param.internalName {
        return "\(label): \(param.type)"
      }
      return "\(label) \(param.internalName): \(param.type)"
    }
    return "_ \(param.internalName): \(param.type)"
  }.joined(separator: ", ")

  let prefix = access.isEmpty ? "" : "\(access) "
  let asyncSuffix = method.isAsync ? " async" : ""
  let throwsSuffix = method.throwsEffect.keyword.map { " \($0)" } ?? ""
  let returnSuffix = method.returnType.map { " -> \($0)" } ?? ""
  let whereSuffix = method.genericWhereClause.map { " \($0)" } ?? ""
  return "\(prefix)func \(method.name)\(method.genericParameterClause)(\(params))\(asyncSuffix)\(throwsSuffix)\(returnSuffix)\(whereSuffix)"
}

extension ProtocolMethodInfo {

  // MARK: Fileprivate

  fileprivate func rethrowingBodyForwardingCall(
    enclosingIsolation: TestDoubleIsolation
  ) -> String? {
    guard isRethrowing else { return nil }

    let effectiveIsolation: TestDoubleIsolation = isConcurrent ? .nonisolated : enclosingIsolation

    for parameter in parameters {
      guard
        let parsed = parsedParameterType(from: parameter.type)
      else {
        continue
      }
      let unwrapped = unwrapOuterTypeWrappers(parsed)
      guard
        let function = unwrapped.base.as(FunctionTypeSyntax.self),
        function.parameters.isEmpty,
        !unwrapped.specifiers.contains("isolated"),
        canForwardFunctionReturnType(
          function.returnClause.type.trimmedDescription,
          for: returnType,
        )
      else {
        continue
      }

      var needsAwait = function.effectSpecifiers?.asyncSpecifier != nil
      var canForward = true

      for attribute in unwrapped.attributes {
        let attributeName = unqualifiedAttributeName(of: attribute)
        if Self.nonIsolationFunctionAttributes.contains(attributeName) {
          continue
        }
        if attributeName == "isolated" {
          needsAwait = true
        } else if attributeName == "MainActor" {
          switch effectiveIsolation {
          case .mainActor:
            break
          case .nonisolated:
            needsAwait = true
          case .unannotated:
            canForward = false
          }
        } else {
          switch effectiveIsolation {
          case .mainActor, .nonisolated:
            if isAsync {
              needsAwait = true
            } else {
              canForward = false
            }

          case .unannotated:
            canForward = false
          }
        }
      }

      guard canForward, !needsAwait || isAsync else { continue }

      let needsTry: Bool =
        if let throwsClause = function.effectSpecifiers?.throwsClause {
          !isNeverTypeSpelling(throwsClause.type?.trimmedDescription)
        } else {
          false
        }
      let tryPrefix = needsTry ? "try " : ""
      let awaitPrefix = needsAwait ? "await " : ""
      return "\(tryPrefix)\(awaitPrefix)\(parameter.internalName)()"
    }

    return nil
  }

  fileprivate func canForwardRethrowingBodyResult(
    enclosingIsolation: TestDoubleIsolation
  ) -> Bool {
    rethrowingBodyForwardingCall(enclosingIsolation: enclosingIsolation) != nil
  }

  // MARK: Private

  private static let nonIsolationFunctionAttributes: Set<String> = [
    "escaping",
    "Sendable",
    "autoclosure",
    "convention",
    "concurrent",
  ]
}

private func unqualifiedAttributeName(of attribute: AttributeSyntax) -> String {
  attribute.attributeName.trimmedDescription
    .split(separator: ".")
    .last
    .map(String.init)
    ?? ""
}

private func isNeverTypeSpelling(_ type: String?) -> Bool {
  guard let trimmed = type?.trimmingWhitespace else { return false }
  return trimmed == "Never" || trimmed == "Swift.Never"
}

private func isVoidTypeSpelling(_ type: String) -> Bool {
  let trimmed = type.trimmingWhitespace
  return trimmed == "Void" || trimmed == "Swift.Void" || trimmed == "()"
}

private func parsedParameterType(from spelling: String) -> TypeSyntax? {
  let trimmed = spelling.trimmingWhitespace
  guard !trimmed.isEmpty else { return nil }
  let source = Parser.parse(source: "func _VISORParameter(_ value: \(trimmed))")
  guard
    !source.hasError,
    source.statements.count == 1,
    let function = source.statements.first?.item.as(FunctionDeclSyntax.self),
    function.signature.effectSpecifiers == nil,
    function.signature.returnClause == nil,
    function.signature.parameterClause.parameters.count == 1,
    let parameter = function.signature.parameterClause.parameters.first,
    parameter.ellipsis == nil,
    parameter.defaultValue == nil
  else {
    return nil
  }
  return parameter.type
}

private func unwrapOuterTypeWrappers(_ type: TypeSyntax) -> (
  attributes: [AttributeSyntax],
  specifiers: [String],
  base: TypeSyntax,
) {
  var attributes = [AttributeSyntax]()
  var specifiers = [String]()
  var current = type

  while true {
    if let attributed = current.as(AttributedTypeSyntax.self) {
      for element in attributed.attributes {
        if let attribute = element.as(AttributeSyntax.self) {
          attributes.append(attribute)
        }
      }
      for element in attributed.specifiers {
        if let simple = element.as(SimpleTypeSpecifierSyntax.self) {
          specifiers.append(simple.specifier.text)
        }
      }
      current = attributed.baseType
    } else if
      let tuple = current.as(TupleTypeSyntax.self),
      tuple.elements.count == 1,
      let element = tuple.elements.first,
      element.firstName == nil,
      element.secondName == nil,
      element.ellipsis == nil
    {
      current = element.type
    } else {
      break
    }
  }
  return (attributes, specifiers, current)
}

private func stripTopLevelTypeModifiers(
  from typeString: String,
  removingAttributes removedAttributes: Set<String>,
  removingSpecifiers removedSpecifiers: Set<String>,
) -> String {
  let trimmed = typeString.trimmingWhitespace
  guard let parsed = parsedParameterType(from: trimmed) else { return trimmed }

  var keptSpecifiers = [String]()
  var keptAttributes = [String]()
  var didRemoveModifier = false
  var current = parsed

  while true {
    if let attributed = current.as(AttributedTypeSyntax.self) {
      for element in attributed.specifiers {
        if
          let simple = element.as(SimpleTypeSpecifierSyntax.self),
          removedSpecifiers.contains(simple.specifier.text)
        {
          didRemoveModifier = true
          continue
        }
        keptSpecifiers.append(element.trimmedDescription)
      }
      for element in attributed.attributes {
        if
          let attribute = element.as(AttributeSyntax.self),
          removedAttributes.contains(attribute.attributeName.trimmedDescription)
        {
          didRemoveModifier = true
          continue
        }
        keptAttributes.append(element.trimmedDescription)
      }
      current = attributed.baseType
    } else if
      let tuple = current.as(TupleTypeSyntax.self),
      tuple.elements.count == 1,
      let element = tuple.elements.first,
      element.firstName == nil,
      element.secondName == nil,
      element.ellipsis == nil
    {
      current = element.type
    } else {
      break
    }
  }

  guard didRemoveModifier else { return trimmed }

  let prefixParts = keptSpecifiers + keptAttributes
  if prefixParts.isEmpty {
    return current.trimmedDescription
  }
  return "\(prefixParts.joined(separator: " ")) \(current.trimmedDescription)"
}

private func canForwardFunctionReturnType(_ functionReturnType: String?, for methodReturnType: String?) -> Bool {
  guard let functionReturnType else { return false }

  if let methodReturnType {
    if isVoidTypeSpelling(methodReturnType) {
      return isVoidTypeSpelling(functionReturnType)
    }
    return functionReturnType.trimmingWhitespace == methodReturnType.trimmingWhitespace
  }

  return isVoidTypeSpelling(functionReturnType)
}

// MARK: - FunctionTypeFinder

private final class FunctionTypeFinder: SyntaxVisitor {
  var found = false

  override func visit(_: FunctionTypeSyntax) -> SyntaxVisitorContinueKind {
    found = true
    return .skipChildren
  }
}
