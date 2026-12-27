import Foundation

/// One answer per question, kept locally until the whole request is ready.
struct QuestionDraft {
    private var choices: [String: [String]] = [:]
    private var custom: [String: String] = [:]

    func isSelected(_ value: String, for question: UserInputQuestionRecord) -> Bool {
        choices[question.id]?.contains(value) == true
    }

    mutating func select(_ value: String, for question: UserInputQuestionRecord) {
        if question.multiSelect == true {
            if isSelected(value, for: question) {
                choices[question.id]?.removeAll { $0 == value }
            } else {
                choices[question.id, default: []].append(value)
            }
        } else {
            choices[question.id] = [value]
            custom[question.id] = nil
        }
    }

    func text(for question: UserInputQuestionRecord) -> String {
        custom[question.id] ?? ""
    }

    mutating func setText(_ text: String, for question: UserInputQuestionRecord) {
        guard question.acceptsText else { return }
        custom[question.id] = text
        if question.multiSelect != true, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            choices[question.id] = nil
        }
    }

    func answer(for question: UserInputQuestionRecord) -> Any? {
        var values = choices[question.id] ?? []
        let text = question.acceptsText ? text(for: question).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !text.isEmpty, !values.contains(text) { values.append(text) }
        guard !values.isEmpty else { return nil }
        if question.multiSelect == true {
            guard values.count >= (question.minSelections ?? 1) else { return nil }
            return values
        }
        return values.first
    }

    func answers(for questions: [UserInputQuestionRecord]) -> [String: Any]? {
        var result: [String: Any] = [:]
        for question in questions {
            guard let answer = answer(for: question), result[question.id] == nil else { return nil }
            result[question.id] = answer
        }
        return result.isEmpty ? nil : result
    }
}

struct ReplyDraft {
    var text = ""
    private var sending: String?

    mutating func beginSend() -> String? {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sending == nil, !message.isEmpty else { return nil }
        sending = text
        return message
    }

    mutating func finishSend(accepted: Bool) {
        if accepted, text == sending { text = "" }
        sending = nil
    }
}
