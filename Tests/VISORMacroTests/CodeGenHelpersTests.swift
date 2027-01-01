//
//  CodeGenHelpersTests.swift
//  VISOR
//

import Testing

#if canImport(VISORTestDoublesMacros)
@testable import VISORTestDoublesMacros

@Suite("Code Generation Helpers")
struct CodeGenHelpersTests {

  @Test(arguments: [
    ("sending String", "String"),
    ("borrowing String", "String"),
    ("consuming String", "String"),
    ("inout String", "String"),
    ("isolated any Actor", "any Actor"),
    ("@escaping @Sendable () -> Void", "@Sendable () -> Void"),
  ])
  func `Normalises parameter-only specifiers for storage`(
    input: String,
    expected: String,
  ) {
    #expect(storageValueType(from: input) == expected)
  }

  @Test
  func `Selects ownership-aware storage snapshot strategies`() {
    #expect(storageSnapshotStrategy(for: "sending String") == .consume)
    #expect(storageSnapshotStrategy(for: "consuming String") == .consume)
    #expect(storageSnapshotStrategy(for: "borrowing String") == .copy)
    #expect(storageSnapshotStrategy(for: "isolated any Actor") == .copy)
    #expect(storageSnapshotStrategy(for: "String") == .none)
  }

  @Test(arguments: [
    ("Swift.Optional<String>", "nil"),
    ("Swift.Bool", "false"),
    ("Swift.Int64", "0"),
    ("Swift.Double", "0.0"),
    ("CoreGraphics.CGFloat", "0.0"),
    ("Foundation.Decimal", "0"),
    ("Swift.String", "\"\""),
    ("Foundation.Data", "Data()"),
    ("Swift.Array<String>", "[]"),
    ("Swift.Dictionary<String, Int>", "[:]"),
    ("Swift.Set<String>", "[]"),
    ("Swift.Void", "()"),
    ("_Concurrency.AsyncStream<Int>", "AsyncStream { $0.finish() }"),
  ])
  func `Recognises canonical qualified spellings for known defaults`(
    input: String,
    expected: String,
  ) {
    #expect(defaultValue(for: input) == expected)
  }

  @Test(arguments: [
    "Feature.Bool",
    "Feature.Array<Int>",
    "Feature.Optional<Int>",
    "Flag",
  ])
  func `Does not infer defaults for arbitrary modules or aliases`(
    input: String
  ) {
    #expect(defaultValue(for: input) == nil)
  }

  @Test
  func `Disambiguates same-label overloads by parameter type`() {
    let prefixes = uniqueMethodPrefixes(for: [
      testMethod(name: "send", parameterType: "String", returnType: nil),
      testMethod(name: "send", parameterType: "Int", returnType: nil),
    ])

    #expect(prefixes == [
      "sendValueReturningVoidWithString",
      "sendValueReturningVoidWithInt",
    ])
  }

  @Test
  func `Uses deterministic ordinals when sanitised types still collide`() {
    let prefixes = uniqueMethodPrefixes(for: [
      testMethod(name: "consume", parameterType: "Int", returnType: nil, externalLabel: nil),
      testMethod(name: "consume", parameterType: "[Int]", returnType: nil, externalLabel: nil),
    ])

    #expect(prefixes == [
      "consumeIntReturningVoidWithIntOverload1",
      "consumeIntReturningVoidWithIntOverload2",
    ])
  }

  @Test
  func `Inspects top-level function types and escaping attributes without misreading nested closures`() {
    #expect(isFunctionType("() -> Void"))
    #expect(isFunctionType("@escaping (String) -> Void"))
    #expect(isFunctionType("(@escaping () -> Void) -> Void"))
    #expect(!isFunctionType("(() -> Void)?"))
    #expect(!isFunctionType("[() -> Void]"))
    #expect(containsFunctionType("(() -> Void)?"))
    #expect(containsFunctionType("[() -> Void]"))

    #expect(!isEscapingFunctionType("(@escaping () -> Void) -> Void"))
    #expect(isNonEscapingFunctionType("(@escaping () -> Void) -> Void"))
    #expect(isEscapingFunctionType("@escaping (@escaping () -> Void) -> Void"))
    #expect(!isNonEscapingFunctionType("(() -> Void)?"))
    #expect(!isNonEscapingFunctionType("[() -> Void]"))

    #expect(stripEscaping(from: "@escaping (@escaping () -> Void) -> Void") == "(@escaping () -> Void) -> Void")
    #expect(stripEscaping(from: "@escaping() -> Void") == "() -> Void")
    #expect(stripEscaping(from: "inout @escaping () -> Void") == "inout () -> Void")
    #expect(stripEscaping(from: "@autoclosure () -> String") == "() -> String")
    #expect(stripEscaping(from: "@autoclosure @escaping () -> String") == "() -> String")
    #expect(stripEscaping(from: "(@escaping () -> Void)") == "() -> Void")
    #expect(storageValueType(from: "sending @escaping @Sendable () -> Void") == "@Sendable () -> Void")
    #expect(storageValueType(from: "(sending String)") == "String")
    #expect(storageValueType(from: "@autoclosure @escaping () -> String") == "() -> String")
    #expect(!isFunctionType("() -> Void, Int"))
    #expect(!isFunctionType("() -> Void = {}"))
    #expect(!isFunctionType("() -> Void..."))
  }

  @Test
  func `Forwards zero-argument rethrowing closures with attributes and nested function returns`() {
    let mainActorSyncMethod = rethrowingMethod(
      name: "run",
      parameterName: "body",
      parameterType: "@MainActor () throws -> String",
      isAsync: false,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: mainActorSyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .mainActor,
    ) == ["    return try body()"])
    #expect(generateFallbackBodyLines(
      method: mainActorSyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .nonisolated,
    ) == [
      "    fatalError(\"No generated default for run(); provide a manual implementation for this method\")"
    ])
    #expect(generateFallbackBodyLines(
      method: mainActorSyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .unannotated,
    ) == [
      "    fatalError(\"No generated default for run(); provide a manual implementation for this method\")"
    ])

    let mainActorAsyncMethod = rethrowingMethod(
      name: "run",
      parameterName: "body",
      parameterType: "@MainActor @Sendable () throws -> String",
      isAsync: true,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: mainActorAsyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .nonisolated,
    ) == ["    return try await body()"])
    #expect(generateFallbackBodyLines(
      method: mainActorAsyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .mainActor,
    ) == ["    return try body()"])

    let concurrentMainActorMethod = rethrowingMethod(
      name: "run",
      parameterName: "body",
      parameterType: "@MainActor @Sendable () throws -> String",
      isAsync: true,
      isConcurrent: true,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: concurrentMainActorMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .mainActor,
    ) == ["    return try await body()"])

    let isolatedAnySyncMethod = rethrowingMethod(
      name: "run",
      parameterName: "body",
      parameterType: "@isolated(any) () throws -> String",
      isAsync: false,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: isolatedAnySyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .mainActor,
    ) == [
      "    fatalError(\"No generated default for run(); provide a manual implementation for this method\")"
    ])

    let isolatedAnyAsyncMethod = rethrowingMethod(
      name: "run",
      parameterName: "body",
      parameterType: "@isolated(any) () throws -> String",
      isAsync: true,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: isolatedAnyAsyncMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .mainActor,
    ) == ["    return try await body()"])

    let neverThrowingMethod = rethrowingMethod(
      name: "evaluate",
      parameterName: "body",
      parameterType: "() throws(Never) -> String",
      isAsync: false,
      returnType: "String",
    )
    #expect(generateFallbackBodyLines(
      method: neverThrowingMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .nonisolated,
    ) == ["    return body()"])

    let explicitVoidMethod = rethrowingMethod(
      name: "perform",
      parameterName: "body",
      parameterType: "() throws -> ()",
      isAsync: false,
      returnType: "Void",
    )
    #expect(generateFallbackBodyLines(
      method: explicitVoidMethod,
      returnStorageName: nil,
      style: .explicitReturn,
      isolation: .nonisolated,
    ) == ["    return try body()"])

    let curriedMethod = rethrowingMethod(
      name: "make",
      parameterName: "builder",
      parameterType: "() throws -> () -> Int",
      isAsync: false,
      returnType: "() -> Int",
    )
    #expect(generateFallbackBodyLines(
      method: curriedMethod,
      returnStorageName: nil,
      style: .explicitReturn,
    ) == ["    return try builder()"])

    let syncMethodWithAsyncClosure = rethrowingMethod(
      name: "schedule",
      parameterName: "work",
      parameterType: "() async throws -> Void",
      isAsync: false,
      returnType: nil,
    )
    #expect(generateFallbackBodyLines(
      method: syncMethodWithAsyncClosure,
      returnStorageName: nil,
      style: .explicitReturn,
    ).isEmpty)
  }
}

private func rethrowingMethod(
  name: String,
  parameterName: String,
  parameterType: String,
  isAsync: Bool,
  isConcurrent: Bool = false,
  returnType: String?,
) -> ProtocolMethodInfo {
  ProtocolMethodInfo(
    name: name,
    genericParameterClause: "",
    genericWhereClause: nil,
    genericParameterNames: [],
    explicitlySendableGenericParameterNames: [],
    parameters: [ParameterInfo(
      externalLabel: nil,
      internalName: parameterName,
      type: parameterType,
      isInout: false,
    )],
    isAsync: isAsync,
    isConcurrent: isConcurrent,
    throwsEffect: .rethrows,
    returnType: returnType,
    defaultReturnExpression: nil,
  )
}

private func testMethod(
  name: String,
  parameterType: String,
  returnType: String?,
  externalLabel: String? = "value",
) -> ProtocolMethodInfo {
  ProtocolMethodInfo(
    name: name,
    genericParameterClause: "",
    genericWhereClause: nil,
    genericParameterNames: [],
    explicitlySendableGenericParameterNames: [],
    parameters: [ParameterInfo(
      externalLabel: externalLabel,
      internalName: "value",
      type: parameterType,
      isInout: false,
    )],
    isAsync: false,
    isConcurrent: false,
    throwsEffect: .none,
    returnType: returnType,
    defaultReturnExpression: nil,
  )
}

#endif
