//
//  MacroSupport.swift
//  VISOR
//

import SwiftSyntax

// MARK: - AttributeName

package enum AttributeName {
  package static let bound = "Bound"
  package static let reaction = "Reaction"
  package static let defaultValue = "DefaultValue"
  package static let defaultReturn = "DefaultReturn"
  package static let observable = "Observable"
  package static let observationState = "ObservationState"
}

// MARK: - Access Level Helper

/// Returns the access-level keyword for any declaration group (class, struct, enum, etc.)
/// or empty string for `internal` (Swift's default, omitted to reduce noise).
package func accessLevel(of declaration: some DeclGroupSyntax) -> String {
  for modifier in declaration.modifiers {
    switch modifier.name.text {
    case "open", "public", "package", "fileprivate", "private":
      return modifier.name.text
    default:
      continue
    }
  }
  return ""
}

// MARK: - AttributeListSyntax

extension AttributeListSyntax {
  package func visorAttribute(named name: String) -> AttributeSyntax? {
    compactMap { $0.as(AttributeSyntax.self) }.first { attribute in
      attribute.attributeName.trimmedDescription
        .split(separator: ".")
        .last == Substring(name)
    }
  }

  package func visorContains(named name: String) -> Bool {
    visorAttribute(named: name) != nil
  }
}

// MARK: - String

extension String {
  package var capitalisedFirst: String {
    guard let first else { return self }
    return first.uppercased() + dropFirst()
  }

  package var trimmingWhitespace: String {
    let start = firstIndex(where: { !$0.isWhitespace }) ?? startIndex
    let end = lastIndex(where: { !$0.isWhitespace }).map(index(after:)) ?? endIndex
    if start == startIndex, end == endIndex { return self }
    return String(self[start..<end])
  }

  package func containsTypeIdentifier(_ identifier: String) -> Bool {
    var current = startIndex
    while current < endIndex {
      guard self[current...].hasPrefix(identifier) else {
        formIndex(after: &current)
        continue
      }

      let range = current..<index(current, offsetBy: identifier.count)
      let before = range.lowerBound == startIndex ? nil : self[index(before: range.lowerBound)]
      let after = range.upperBound == endIndex ? nil : self[range.upperBound]
      let hasIdentifierBoundaryBefore = before.map { !$0.isIdentifierCharacter } ?? true
      let hasIdentifierBoundaryAfter = after.map { !$0.isIdentifierCharacter } ?? true
      if hasIdentifierBoundaryBefore, hasIdentifierBoundaryAfter {
        return true
      }

      formIndex(after: &current)
    }

    return false
  }

  package func firstRange(of needle: String) -> Range<String.Index>? {
    var current = startIndex
    while current < endIndex {
      if self[current...].hasPrefix(needle) {
        return current..<index(current, offsetBy: needle.count)
      }
      formIndex(after: &current)
    }
    return nil
  }
}

extension Character {
  fileprivate var isIdentifierCharacter: Bool {
    isLetter || isNumber || self == "_"
  }
}
