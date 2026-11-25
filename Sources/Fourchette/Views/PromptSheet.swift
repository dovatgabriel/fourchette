import SwiftUI

/// Text fields for a `Prompt`, with Cancel and the prompt's confirm button (↩).
struct PromptSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State var prompt: Prompt
    @FocusState private var focused: Int?

    static let width: CGFloat = 380

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s4) {
            Text(prompt.title).font(theme.title)
            ForEach(prompt.fields.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: theme.s1) {
                    Text(prompt.fields[i].label).font(theme.small).foregroundStyle(theme.textTertiary)
                    TextField(prompt.fields[i].placeholder, text: $prompt.fields[i].value)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused, equals: i)
                        .onSubmit(confirm)
                }
            }
            HStack(spacing: theme.s3) {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.confirm, action: confirm).keyboardShortcut(.defaultAction).disabled(!isComplete)
            }
        }
        .padding(theme.s6)
        .frame(width: Self.width)
        .onAppear { focused = 0 }
    }

    /// The first field is always the required one (a name); the others are optional.
    private var isComplete: Bool {
        !(prompt.fields.first?.value.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    private func confirm() {
        guard isComplete else { return }
        let values = prompt.fields.map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        let run = prompt.run
        dismiss()
        Task { await run(values) }
    }
}
