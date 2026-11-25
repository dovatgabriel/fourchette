import GitKit
import SwiftUI

/// ⌘, window.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    static let width: CGFloat = 460

    @AppStorage(ReviewModel.modelKey) private var reviewModel = ClaudeReviewer.defaultModel

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Code Review") {
                Picker("Claude model", selection: $reviewModel) {
                    Text("Opus").tag("opus")
                    Text("Sonnet").tag("sonnet")
                    Text("Haiku").tag("haiku")
                }
                Text("Reviews run through Claude Code (the `claude` command) and the account it's signed in to; no API key is stored. Opus finds the most, Haiku is the fastest.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Continuous Integration") {
                Toggle("Show pipelines and pull/merge requests", isOn: $model.ciEnabled)
                Text("Uses the gh (GitHub) or glab (GitLab) command-line tool you're logged into; no token is stored. Checks every 10 seconds while a pipeline runs, every minute otherwise, and not while Fourchette is in the background.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}
