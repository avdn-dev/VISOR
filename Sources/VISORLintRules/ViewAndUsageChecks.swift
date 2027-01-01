// Created by avdn-dev.

import SwiftSyntax

func unawaitedActionHandleMessage(for awaited: AwaitExprSyntax, types: ImportedTypes) -> String? {
  guard types.modules.contains("VISOR") || types.modules.contains("VISORTesting") else { return nil }
  guard
    let call = awaited.expression.as(FunctionCallExprSyntax.self),
    call.arguments.count == 1,
    call.arguments.first?.label == nil,
    call.trailingClosure == nil
  else { return nil }

  if let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "handle" {
    guard let base = member.base, isKnownViewModelReceiver(base, at: call, types: types) else { return nil }
    return "handle(_:) returns ActionCompletion synchronously. Call await ...handle(...).wait() to wait for completion."
  }
  if
    let reference = call.calledExpression.as(DeclReferenceExprSyntax.self),
    reference.baseName.text == "handle",
    enclosingModelName(of: call, in: types) != nil,
    !isShadowedInScope("handle", at: call)
  {
    return "handle(_:) returns ActionCompletion synchronously. Call await handle(...).wait() to wait for completion."
  }
  return nil
}

private func isKnownViewModelReceiver(
  _ base: ExprSyntax,
  at call: FunctionCallExprSyntax,
  types: ImportedTypes,
) -> Bool {
  if let path = memberPath(base) {
    if path == ["self"], enclosingModelName(of: call, in: types) != nil {
      return true
    }
    if
      path == ["viewModel"] || path == ["self", "viewModel"],
      isInsideLazyView(call, types: types),
      declaration(of: base, implicitMember: "viewModel") != nil
    {
      return true
    }
  }
  guard let decl = declaration(of: base) else { return false }
  if let binding = decl.as(PatternBindingSyntax.self) {
    if let type = binding.typeAnnotation?.type, matchesKnownViewModelType(type, in: types) {
      return true
    }
    if
      let initCall = binding.initializer?.value.as(FunctionCallExprSyntax.self),
      let typeName = constructorTypeWords(initCall, annotatedType: binding.typeAnnotation?.type).last,
      types.models.contains(typeName)
    {
      return true
    }
  } else if let parameter = decl.as(FunctionParameterSyntax.self) {
    if matchesKnownViewModelType(parameter.type, in: types) {
      return true
    }
  }
  return false
}

private func matchesKnownViewModelType(_ type: TypeSyntax, in types: ImportedTypes) -> Bool {
  var current = type
  while true {
    if let optional = current.as(OptionalTypeSyntax.self) {
      current = optional.wrappedType
    } else if let iuo = current.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
      current = iuo.wrappedType
    } else if let attributed = current.as(AttributedTypeSyntax.self) {
      current = attributed.baseType
    } else if let tuple = current.as(TupleTypeSyntax.self), tuple.elements.count == 1, let single = tuple.elements.first {
      current = single.type
    } else {
      break
    }
  }
  if let identifier = current.as(IdentifierTypeSyntax.self) {
    return types.models.contains(identifier.name.text)
  }
  if let member = current.as(MemberTypeSyntax.self) {
    return types.models.contains(member.name.text)
  }
  return false
}

private func isInsideLazyView(_ node: some SyntaxProtocol, types: ImportedTypes) -> Bool {
  var current = node.parent
  while let ancestor = current {
    if let structure = ancestor.as(StructDeclSyntax.self) {
      return structure.attributes.contains { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, at: attribute, module: "VISOR", name: "LazyViewModel")
      }
    }
    if
      let ext = ancestor.as(ExtensionDeclSyntax.self),
      ext.extendedType.words.count == 1,
      let name = ext.extendedType.words.first
    {
      return types.lazyViewTypes.contains(name)
    }
    if ancestor.is(ClassDeclSyntax.self) || ancestor.is(EnumDeclSyntax.self) || ancestor.is(ActorDeclSyntax.self) {
      return false
    }
    current = ancestor.parent
  }
  return false
}

extension UsageVisitor {

  // MARK: Internal

  func checkUnawaitedActionHandle(_ awaited: AwaitExprSyntax) {
    guard let message = unawaitedActionHandleMessage(for: awaited, types: types) else { return }
    emit(Syntax(awaited), .unawaitedActionHandle, message)
  }

  func checkRawStateMutationInView(_ subscriptCall: SubscriptCallExprSyntax) {
    guard
      types.modules.contains("VISOR"),
      subscriptCall.arguments.count == 1,
      let argument = subscriptCall.arguments.first,
      argument.label == nil,
      argument.expression.is(KeyPathExprSyntax.self),
      isInsideSwiftUIView(subscriptCall)
    else { return }

    let base = subscriptCall.calledExpression
    if isRawBindableState(base) {
      emit(
        Syntax(subscriptCall),
        .rawStateMutationInView,
        "Mutate model state through @StateBinding or send(_:) instead of binding State directly from a view.",
      )
      return
    }
    guard isViewStateTarget(base), isMutatingSubscriptUse(subscriptCall) else { return }
    emit(
      Syntax(subscriptCall),
      .rawStateMutationInView,
      "Mutate model state through @StateBinding or send(_:) instead of writing State directly from a view.",
    )
  }

  func checkRedundantTaskAroundDispatch(_ call: FunctionCallExprSyntax) {
    guard
      includeIdioms,
      types.modules.contains("VISOR"),
      isDirectTaskCall(call),
      isUnstoredStatement(call),
      let closure = call.trailingClosure ?? call.arguments.first(where: { $0.label?.text == "operation" })?.expression
        .as(ClosureExprSyntax.self),
      let statement = singleExpression(closure.statements),
      isSingleActionDispatch(statement)
    else { return }

    emit(
      Syntax(call.calledExpression),
      .redundantTaskAroundActionDispatch,
      "handle(_:) and send(_:) are synchronous. Call them directly instead of wrapping a fire-and-forget Task around .wait().",
    )
  }

  func checkInternalBridgeReference(_ node: Syntax, name: String) {
    guard
      !types.hasTestableVisorImport,
      Self.internalBridgeNames.contains(name),
      !types.declaredTypes.contains(name),
      !(name == "_StateField" && isStateFieldKeyPathTypeArgument(node))
    else { return }
    emit(
      node,
      .internalVisorBridgeUsage,
      "`\(name)` is a VISOR macro bridge and is not part of the public API.",
    )
  }

  // MARK: Private

  private static let internalBridgeNames: Set<String> = [
    "_visorRouter",
    "_visorLazyViewModelContent",
    "_LazyViewModelState",
    "_LazyViewModelPresentation",
    "_LazyViewModelStateValue",
    "_FlatComponent",
    "_FlatHost",
    "_PreparedSlot",
    "_ComponentBody",
    "_PreparedViewBody",
    "_ObservationRecipeVisitor",
    "_visorRecordMutation",
    "_StateField",
    "_ViewModelBinding",
    "_TestDoubleStorage",
  ]

  private func isStateFieldKeyPathTypeArgument(_ node: Syntax) -> Bool {
    guard
      let typeNode = node.parent,
      typeNode.is(IdentifierTypeSyntax.self) || typeNode.is(MemberTypeSyntax.self),
      let argument = typeNode.parent?.as(GenericArgumentSyntax.self),
      let clause = argument.parent?.parent?.as(GenericArgumentClauseSyntax.self),
      let outerType = clause.parent
    else { return false }

    if let identifier = outerType.as(IdentifierTypeSyntax.self) {
      return identifier.name.text == "KeyPath"
    }
    if let member = outerType.as(MemberTypeSyntax.self) {
      return member.name.text == "KeyPath" && member.baseType.words == ["Swift"]
    }
    return false
  }

  private func isInsideSwiftUIView(_ node: some SyntaxProtocol) -> Bool {
    var current = node.parent
    while let ancestor = current {
      if let structure = ancestor.as(StructDeclSyntax.self) {
        return types.viewTypes.contains(structure.name.text)
      }
      if
        let ext = ancestor.as(ExtensionDeclSyntax.self),
        ext.extendedType.words.count == 1,
        let name = ext.extendedType.words.first
      {
        return types.viewTypes.contains(name)
      }
      if ancestor.is(ClassDeclSyntax.self) || ancestor.is(EnumDeclSyntax.self) || ancestor.is(ActorDeclSyntax.self) {
        return false
      }
      current = ancestor.parent
    }
    return false
  }

  private func isRawBindableState(_ expression: ExprSyntax) -> Bool {
    if let path = memberPath(expression) {
      if path == ["$state"] || path == ["self", "$state"] { return true }
      if path == ["$viewModel", "state"] || path == ["self", "$viewModel", "state"] { return true }
    }
    if
      let call = expression.as(FunctionCallExprSyntax.self),
      let first = call.arguments.first,
      call.arguments.count == 1,
      first.label == nil
    {
      let words = constructorTypeWords(call)
      if words == ["Bindable"] || words == ["SwiftUI", ".", "Bindable"] {
        return isViewStateTarget(first.expression)
      }
    }
    return false
  }

  private func isViewStateTarget(_ expression: ExprSyntax) -> Bool {
    guard let path = memberPath(expression) else { return false }
    return path == ["state"] ||
      path == ["self", "state"] ||
      path == ["viewModel", "state"] ||
      path == ["self", "viewModel", "state"]
  }

  private func isMutatingSubscriptUse(_ subscriptCall: SubscriptCallExprSyntax) -> Bool {
    var current = Syntax(subscriptCall)
    while let parent = current.parent {
      if let member = parent.as(MemberAccessExprSyntax.self), member.base?.id == current.id {
        if
          let call = member.parent?.as(FunctionCallExprSyntax.self),
          call.calledExpression.id == member.id
        {
          if ["toggle", "append", "removeAll", "insert", "remove"].contains(member.declName.baseName.text) {
            return true
          }
          break
        }
        current = Syntax(member)
        continue
      }
      if let nestedSubscript = parent.as(SubscriptCallExprSyntax.self), nestedSubscript.calledExpression.id == current.id {
        current = Syntax(nestedSubscript)
        continue
      }
      break
    }
    if
      let sequence = current.parent?.parent?.as(SequenceExprSyntax.self),
      sequence.elements.first?.id == current.id,
      let op = sequence.elements.dropFirst().first
    {
      if op.is(AssignmentExprSyntax.self) { return true }
      if
        let binary = op.as(BinaryOperatorExprSyntax.self)?.operator.text,
        ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(binary)
      {
        return true
      }
    }
    if current.parent?.is(InOutExprSyntax.self) == true {
      return true
    }
    return false
  }

  private func isDirectTaskCall(_ call: FunctionCallExprSyntax) -> Bool {
    guard call.trailingClosure != nil || call.arguments.contains(where: { $0.label?.text == "operation" }) else {
      return false
    }
    // Skip Task.detached / Task.immediateDetached which intentionally alter actor/priority context.
    var callee = call.calledExpression
    if let member = callee.as(MemberAccessExprSyntax.self) {
      guard member.declName.baseName.text == "init", let base = member.base else { return false }
      callee = base
    }
    if let generic = callee.as(GenericSpecializationExprSyntax.self) {
      callee = generic.expression
    }
    guard let path = memberPath(callee) else { return false }
    return path == ["_Concurrency", "Task"] || (path == ["Task"] && !types.isUnqualifiedSymbolShadowed("Task", at: call))
  }

  private func isUnstoredStatement(_ call: FunctionCallExprSyntax) -> Bool {
    if let item = call.parent?.as(CodeBlockItemSyntax.self) {
      return !isImplicitReturnValue(item)
    }
    if
      let sequence = call.parent?.parent?.as(SequenceExprSyntax.self),
      sequence.elements.count == 3,
      sequence.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
      sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      sequence.elements.last?.id == call.id,
      sequence.parent?.is(CodeBlockItemSyntax.self) == true
    {
      return true
    }
    return false
  }

  private func isImplicitReturnValue(_ item: CodeBlockItemSyntax) -> Bool {
    guard
      let list = item.parent?.as(CodeBlockItemListSyntax.self),
      list.count == 1,
      let owner = list.parent
    else { return false }

    if owner.is(AccessorBlockSyntax.self) || owner.is(AccessorDeclSyntax.self) {
      return true
    }
    if let block = owner.as(CodeBlockSyntax.self) {
      if block.parent?.is(AccessorDeclSyntax.self) == true {
        return true
      }
      if
        let function = block.parent?.as(FunctionDeclSyntax.self),
        let returnType = function.signature.returnClause?.type
      {
        return !isVoidReturnType(returnType)
      }
    }
    if
      let closure = owner.as(ClosureExprSyntax.self),
      let returnType = closure.signature?.returnClause?.type
    {
      return !isVoidReturnType(returnType)
    }
    return false
  }

  private func isVoidReturnType(_ type: TypeSyntax) -> Bool {
    let words = type.words
    return words == ["Void"] || words == ["Swift", ".", "Void"] || words == ["(", ")"]
  }

  private func isSingleActionDispatch(_ expression: ExprSyntax) -> Bool {
    let target: ExprSyntax =
      if
        let sequence = expression.as(SequenceExprSyntax.self),
        sequence.elements.count == 3,
        sequence.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
        sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
        let rhs = sequence.elements.last
      {
        rhs
      } else {
        expression
      }
    guard
      let awaited = target.as(AwaitExprSyntax.self),
      let outerCall = awaited.expression.as(FunctionCallExprSyntax.self),
      outerCall.arguments.isEmpty,
      outerCall.trailingClosure == nil,
      let member = outerCall.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "wait",
      let rawBase = member.base
    else { return false }

    // `await send(.action)?.wait()`, `await viewModel.handle(.action).wait()`, or `await handle(.action).wait()`
    let base = rawBase.as(OptionalChainingExprSyntax.self)?.expression ?? rawBase
    return isHandleOrSendCall(base)
  }

  private func isHandleOrSendCall(_ expression: ExprSyntax) -> Bool {
    guard
      let call = expression.as(FunctionCallExprSyntax.self),
      call.arguments.count == 1,
      call.arguments.first?.label == nil,
      call.trailingClosure == nil
    else { return false }

    if let path = memberPath(call.calledExpression) {
      if path == ["send"] || path == ["self", "send"] {
        return true
      }
      if path == ["handle"], enclosingModelName(of: call, in: types) != nil, !isShadowedInScope("handle", at: call) {
        return true
      }
      if path.count >= 2, path.last == "handle" {
        return true
      }
    }
    return false
  }
}
