import Foundation

/// A bounded view of the newest reasoning, retaining absolute step numbers.
public struct ReasoningWindow {
    public struct Step: Identifiable {
        public let number: Int
        public let text: String
        public var id: Int { number }
    }

    public let steps: [Step]
    public let total: Int

    public init(_ reasoning: String, characterLimit: Int = 2_000) {
        let spaces = CharacterSet.whitespaces
        if characterLimit <= 0 {
            var count = 0
            var inStep = false
            for scalar in reasoning.unicodeScalars {
                if scalar == "\n" {
                    inStep = false
                } else if !inStep && !spaces.contains(scalar) {
                    count += 1
                    inStep = true
                }
            }
            total = count
            steps = []
            return
        }
        let lines = reasoning.unicodeScalars.split(separator: "\n")
            .filter { $0.contains { !spaces.contains($0) } }
        total = lines.count
        var window: [Step] = []
        var remaining = characterLimit
        for index in lines.indices.reversed() {
            guard remaining > 0 else { break }
            let line = String(lines[index])
            let length = line.count
            if length > remaining {
                // A single unbroken paragraph must not bypass the render cap.
                if window.isEmpty {
                    window.append(Step(number: index + 1, text: "…" + line.suffix(remaining - 1)))
                }
                break
            }
            window.append(Step(number: index + 1, text: line))
            remaining -= length
        }
        steps = window.reversed()
    }
}
