import Foundation

/// A simple check that a grown-up is at the iPad before the parent area opens: a sum a young
/// child will not do by accident. It is not a password and keeps nothing secret.
public struct GrownUpGate: Sendable, Equatable {
    public let a: Int
    public let b: Int

    public var question: String { "What is \(a) \u{00D7} \(b)?" }
    public var answer: Int { a * b }

    public init(a: Int, b: Int) {
        self.a = a
        self.b = b
    }

    /// A new sum: a two-digit number times a single digit (not a round one), so the answer is
    /// not guessable and not a times-table a first-grader knows by heart.
    public static func random<G: RandomNumberGenerator>(using generator: inout G) -> GrownUpGate {
        GrownUpGate(a: Int.random(in: 13...29, using: &generator), b: Int.random(in: 4...9, using: &generator))
    }

    public static func random() -> GrownUpGate {
        var g = SystemRandomNumberGenerator()
        return random(using: &g)
    }

    /// Whether what was typed is the answer. Anything else, including blank or letters, is not.
    public func accepts(_ typed: String) -> Bool {
        Int(typed.trimmingCharacters(in: .whitespaces)) == answer
    }
}
