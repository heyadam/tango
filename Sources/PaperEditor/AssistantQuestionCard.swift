import SwiftUI

/// A question the assistant asked, in the chat: each thing it asks with its choices as
/// buttons and a field for an answer of the person's own. Once answered it folds to what
/// was said.
struct AssistantQuestionCard: View {
    let question: AssistantQuestion
    let session: AssistantSession

    /// The choices taken so far, by the question's place.
    @State private var picked: [Int: Set<String>] = [:]
    /// What was typed in place of a choice, or beside the choices of a question that takes several.
    @State private var typed: [Int: String] = [:]

    /// One question with one choice to make is answered by the click itself.
    private var answersOnClick: Bool { question.items.count == 1 && !question.items[0].multiSelect }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(question.items) { item in
                VStack(alignment: .leading, spacing: 7) {
                    heading(item)
                    switch question.state {
                    case .waiting:
                        choices(item)
                    case let .answered(answers):
                        Label(item.id < answers.count ? answers[item.id] : "", systemImage: "checkmark")
                            .font(AssistantStyle.small.weight(.medium))
                            .foregroundStyle(AssistantStyle.text)
                            .fixedSize(horizontal: false, vertical: true)
                    case .dismissed:
                        Text("Not answered")
                            .font(AssistantStyle.small)
                            .foregroundStyle(AssistantStyle.faint)
                    }
                }
            }
            if question.state == .waiting, !answersOnClick {
                HStack {
                    Spacer(minLength: 0)
                    Button("Answer") { submit() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(question.items.contains { answer(to: $0).isEmpty })
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AssistantStyle.cardFill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(
                    question.state == .waiting ? AnyShapeStyle(Color.accentColor.opacity(0.45)) : AnyShapeStyle(AssistantStyle.subtleLine),
                    lineWidth: 1
                )
        }
    }

    private func heading(_ item: AssistantQuestion.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !item.header.isEmpty {
                Label(item.header, systemImage: "questionmark.bubble")
                    .font(AssistantStyle.micro.weight(.semibold))
                    .foregroundStyle(question.state == .waiting ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
            }
            Text(item.question)
                .font(AssistantStyle.small.weight(question.state == .waiting ? .semibold : .regular))
                .foregroundStyle(question.state == .waiting ? AssistantStyle.text : AssistantStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder private func choices(_ item: AssistantQuestion.Item) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(item.options, id: \.label) { option in
                let isOn = picked[item.id]?.contains(option.label) == true
                Button {
                    pick(option, of: item)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(isOn: isOn, multi: item.multiSelect))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.faint))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .font(AssistantStyle.small.weight(.medium))
                                .foregroundStyle(AssistantStyle.text)
                            if !option.detail.isEmpty {
                                Text(option.detail)
                                    .font(AssistantStyle.tiny)
                                    .foregroundStyle(AssistantStyle.dim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isOn ? AssistantStyle.accentSoft : AssistantStyle.fill, in: .rect(cornerRadius: 7, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            TextField(
                item.multiSelect ? "Something else to add…" : "Or type your own answer…",
                text: Binding(
                    get: { typed[item.id] ?? "" },
                    set: { text in
                        typed[item.id] = text
                        // One choice or one's own words, not both.
                        if !item.multiSelect, !text.isEmpty { picked[item.id] = nil }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(AssistantStyle.small)
            .onSubmit { if !question.items.contains(where: { answer(to: $0).isEmpty }) { submit() } }
        }
    }

    private func symbol(isOn: Bool, multi: Bool) -> String {
        if multi { return isOn ? "checkmark.square.fill" : "square" }
        return isOn ? "largecircle.fill.circle" : "circle"
    }

    private func pick(_ option: AssistantQuestion.Option, of item: AssistantQuestion.Item) {
        if item.multiSelect {
            picked[item.id, default: []].formSymmetricDifference([option.label])
            return
        }
        picked[item.id] = [option.label]
        typed[item.id] = nil
        if answersOnClick { submit() }
    }

    /// What the person has said to one question so far: the choices taken, in the order
    /// they were offered, and what they typed.
    private func answer(to item: AssistantQuestion.Item) -> String {
        let chosen = item.options.map(\.label).filter { picked[item.id]?.contains($0) == true }
        let own = (typed[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (chosen + (own.isEmpty ? [] : [own])).joined(separator: ", ")
    }

    private func submit() {
        session.answer(question.id, question.items.map(answer(to:)))
    }
}
