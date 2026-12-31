// Created by avdn-dev.

import Foundation
import SwiftSyntax

// MARK: - InlineSuppressions

struct InlineSuppressions {

  // MARK: Lifecycle

  init(tree: SourceFileSyntax, converter: SourceLocationConverter, path: String) {
    let directives = Self.collectDirectives(in: tree, converter: converter)
    var lineRules = [Int: Set<String>]()
    var diagnostics = [LintFinding]()

    // Resolve stacked `disable:next` comments to the next line that is not itself a `disable:next` directive.
    let nextDirectiveLines = Set(directives.filter { $0.kind == .next }.map(\.line))

    for directive in directives {
      if directive.rawRuleIDs.isEmpty {
        diagnostics.append(LintFinding(
          severity: LintRule.invalidSuppression.defaultSeverity,
          path: path,
          line: directive.line,
          column: directive.column,
          rule: LintRule.invalidSuppression.id,
          message: "Specify at least one rule ID after visor-lint:disable:\(directive.kind.rawValue).",
        ))
        continue
      }

      var validRules = Set<String>()
      for ruleID in directive.rawRuleIDs {
        if let rule = LintRule(rawValue: ruleID), rule != .invalidSuppression {
          validRules.insert(rule.id)
        } else {
          diagnostics.append(LintFinding(
            severity: LintRule.invalidSuppression.defaultSeverity,
            path: path,
            line: directive.line,
            column: directive.column,
            rule: LintRule.invalidSuppression.id,
            message: "Unknown visor-lint rule '\(ruleID)' in suppression comment.",
          ))
        }
      }

      guard !validRules.isEmpty else { continue }
      let targetLine: Int
      switch directive.kind {
      case .this:
        targetLine = directive.line

      case .next:
        var candidate = directive.line + 1
        while nextDirectiveLines.contains(candidate) {
          candidate += 1
        }
        targetLine = candidate
      }
      lineRules[targetLine, default: []].formUnion(validRules)
    }

    suppressedByLine = lineRules
    invalidFindings = diagnostics
  }

  // MARK: Internal

  let invalidFindings: [LintFinding]

  func suppresses(_ finding: LintFinding) -> Bool {
    guard finding.rule != LintRule.invalidSuppression.id else { return false }
    return suppressedByLine[finding.line]?.contains(finding.rule) == true
  }

  // MARK: Private

  private enum DirectiveKind: String {
    case next
    case this
  }

  private struct Directive {
    let kind: DirectiveKind
    let line: Int
    let column: Int
    let rawRuleIDs: [String]
  }

  private let suppressedByLine: [Int: Set<String>]

  private static func collectDirectives(
    in tree: SourceFileSyntax,
    converter: SourceLocationConverter,
  ) -> [Directive] {
    var directives = [Directive]()
    for token in tree.tokens(viewMode: .sourceAccurate) {
      appendDirectives(from: token.leadingTrivia, startingAt: token.position, converter: converter, into: &directives)
      appendDirectives(
        from: token.trailingTrivia,
        startingAt: token.endPositionBeforeTrailingTrivia,
        converter: converter,
        into: &directives,
      )
    }
    return directives
  }

  private static func appendDirectives(
    from trivia: Trivia,
    startingAt start: AbsolutePosition,
    converter: SourceLocationConverter,
    into directives: inout [Directive],
  ) {
    var offset = start.utf8Offset
    for piece in trivia {
      if case .lineComment(let comment) = piece, let parsed = parseDirective(comment) {
        let location = converter.location(for: AbsolutePosition(utf8Offset: offset))
        directives.append(Directive(
          kind: parsed.kind,
          line: location.line,
          column: location.column,
          rawRuleIDs: parsed.ruleIDs,
        ))
      }
      offset += piece.sourceLength.utf8Length
    }
  }

  private static func parseDirective(_ comment: String) -> (kind: DirectiveKind, ruleIDs: [String])? {
    let content = comment.dropFirst(2).trimmingCharacters(in: .whitespaces)
    let prefix = "visor-lint:disable:"
    guard content.hasPrefix(prefix) else { return nil }
    let remainder = String(content.dropFirst(prefix.count))
    let parsedKind: (kind: DirectiveKind, afterKind: String)? =
      if remainder.hasPrefix("next") {
        (.next, String(remainder.dropFirst(4)))
      } else if remainder.hasPrefix("this") {
        (.this, String(remainder.dropFirst(4)))
      } else {
        nil
      }
    guard let parsedKind else { return nil }
    let kind = parsedKind.kind
    let afterKind = parsedKind.afterKind
    if let first = afterKind.first, !first.isWhitespace {
      return nil
    }
    // Everything after ` - ` or ` -- ` is a human explanation rather than rule IDs.
    var ruleSegment = afterKind.trimmingCharacters(in: .whitespaces)
    for separator in [" -- ", " - "] {
      if let range = ruleSegment.range(of: separator) {
        ruleSegment = String(ruleSegment[..<range.lowerBound])
      }
    }
    if ruleSegment.hasPrefix("-") {
      ruleSegment = ""
    }
    let ruleIDs = ruleSegment
      .split { $0 == "," || $0.isWhitespace }
      .map(String.init)
      .filter { !$0.isEmpty }
    return (kind, ruleIDs)
  }
}
