import Foundation

/// What stands in the amount field, beside the amount itself. Pure, so every way into and out of the field is tested
/// without a window. Each step returns the amount that holds after it.
nonisolated struct RoomAmountDraft: Equatable, Sendable {
    var text = ""
    private(set) var isTyping = false
    /// What Escape goes back to.
    private var before: Int64?
    /// What the field asked for last. Hearing it back never touches what is being typed.
    private var asked: Int64?

    /// False while what is typed isn't an amount, so nothing is picked for one nobody sees.
    var isAmount: Bool { !isTyping || RoomGoalRulerBridge.typedAmount(text, maximum: RoomGoalRulerBridge.maximumAmountBytes) != nil }

    static func text(_ amount: Int64?) -> String {
        amount.map { RoomGoalRulerBridge.gb($0).formatted(.number.grouping(.never).precision(.fractionLength(0...1))) } ?? ""
    }

    mutating func begin(_ amount: Int64?) {
        isTyping = true
        before = amount
        asked = amount
    }

    /// Follows the typing. What isn't an amount yet changes nothing.
    mutating func follow(_ amount: Int64?, capacityBytes: Int64) -> Int64? {
        guard isTyping, text != Self.text(amount), let bytes = RoomCleanUpPanelState.typed(text, capacityBytes: capacityBytes) else {
            return amount
        }
        asked = bytes > 0 ? bytes : nil
        return asked
    }

    /// Leaving takes what is in the field. Left empty it holds no amount, and anything else goes back to what it was.
    mutating func end(_ amount: Int64?, capacityBytes: Int64) -> Int64? {
        guard isTyping else { return amount }
        let left = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : follow(amount, capacityBytes: capacityBytes)
        isTyping = false
        text = Self.text(left)
        return left
    }

    mutating func revert() -> Int64? {
        isTyping = false
        text = Self.text(before)
        return before
    }

    /// Ten gigabytes up or down from what the field shows. Nil where that changes nothing.
    func stepped(_ amount: Int64?, up: Bool, capacityBytes: Int64) -> Int64? {
        let shown = isTyping ? RoomCleanUpPanelState.typed(text, capacityBytes: capacityBytes) : nil
        return RoomCleanUpPanelState.stepped(shown ?? amount ?? 0, up: up, capacityBytes: capacityBytes)
    }

    mutating func show(_ amount: Int64?) {
        text = Self.text(amount)
        asked = amount
    }

    /// The amount changed. When something else changed it, that wins over what is in the field, and Escape
    /// doesn't bring the old one back.
    mutating func amountChanged(to amount: Int64?) {
        guard !isTyping || amount != asked else { return }
        show(amount)
        before = amount
    }
}
