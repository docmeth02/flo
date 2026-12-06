//
//  SmartRules+Editing.swift
//  Ownwave
//

import Foundation

/// The editor's changes to a draft, each finding its rule or group by id
/// wherever it sits in the tree.
extension SmartRules.Tree {
  func rule(_ id: UUID) -> SmartRules.Rule? { match.rule(id) }

  mutating func editRule(_ id: UUID, _ change: (inout SmartRules.Rule) -> Void) {
    match.modify(id) { node in
      guard case .rule(var rule)? = node else { return }
      change(&rule)
      node = .rule(rule)
    }
  }

  /// Changes the group `id`, the outermost one included.
  mutating func editGroup(_ id: UUID, _ change: (inout SmartRules.Group) -> Void) {
    guard id != match.id else { return change(&match) }
    match.modify(id) { node in
      guard case .group(var group)? = node else { return }
      change(&group)
      node = .group(group)
    }
  }

  /// Removes a rule or a nested group, and with a group's last rule the
  /// group: an empty one could not be saved.
  mutating func remove(_ id: UUID) {
    match.modify(id) { $0 = nil }
    match.dropEmptyGroups()
  }
}

extension SmartRules.Group {
  fileprivate func rule(_ id: UUID) -> SmartRules.Rule? {
    for node in nodes {
      switch node {
      case .rule(let rule) where rule.id == id: return rule
      case .group(let group): if let rule = group.rule(id) { return rule }
      case .rule: break
      }
    }
    return nil
  }

  fileprivate mutating func dropEmptyGroups() {
    nodes = nodes.compactMap { node in
      guard case .group(var group) = node else { return node }
      group.dropEmptyGroups()
      return group.nodes.isEmpty ? nil : .group(group)
    }
  }

  /// Hands the node `id` to `change`, at any depth; a node set to nil is
  /// removed. False when no node has that id.
  @discardableResult
  fileprivate mutating func modify(
    _ id: UUID, _ change: (inout SmartRules.Node?) -> Void
  ) -> Bool {
    for index in nodes.indices {
      if nodes[index].id == id {
        var node: SmartRules.Node? = nodes[index]
        change(&node)
        if let node { nodes[index] = node } else { nodes.remove(at: index) }
        return true
      }
      if case .group(var group) = nodes[index], group.modify(id, change) {
        nodes[index] = .group(group)
        return true
      }
    }
    return false
  }
}
