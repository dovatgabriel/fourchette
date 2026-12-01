import AppKit
import GitKit
import SwiftUI

/// One small glyph per CI status, shared by branches, commits, requests and jobs.
struct CIStatusIcon: View {
    @Environment(\.theme) private var theme
    let status: CIStatus

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: theme.iconSize - 1))
            .foregroundStyle(color)
            .help(label)
            .accessibilityLabel("CI \(label)")
    }

    private var symbol: String {
        switch status {
        case .success: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .running: "circle.dashed"
        case .pending: "clock"
        case .canceled: "slash.circle"
        case .skipped: "minus.circle"
        case .manual: "hand.raised"
        }
    }

    private var color: Color {
        switch status {
        case .success: theme.diffAddedText
        case .failed: theme.diffRemovedText
        case .running: theme.accent
        default: theme.textTertiary
        }
    }

    var label: String {
        switch status {
        case .success: "passed"
        case .failed: "failed"
        case .running: "running"
        case .pending: "pending"
        case .canceled: "canceled"
        case .skipped: "skipped"
        case .manual: "waiting for a manual action"
        }
    }
}

/// A commit's or request's checks: a summary card with its progress bar, then the jobs. Shown only when it had CI.
struct ChecksView: View {
    @Environment(\.theme) private var theme
    let monitor: CIMonitor
    let sha: String

    var body: some View {
        // A stack, not a Group: an empty Group is no view at all, and its `.task` would never run.
        VStack(alignment: .leading, spacing: 0) {
            if let pipeline = monitor.pipelines[sha] {
                VStack(alignment: .leading, spacing: theme.s3) {
                    HStack(spacing: theme.s2) {
                        CIStatusPill(status: pipeline.status)
                        Text(CIProgress.headline(pipeline.jobs, overall: pipeline.status)).fontWeight(.semibold)
                        Spacer(minLength: 0)
                        if let url = pipeline.url {
                            Button("Open Pipeline") { NSWorkspace.shared.open(url) }.buttonStyle(.plain).foregroundStyle(theme.accent)
                                .help("Open the pipeline in the browser")
                        }
                    }
                    .font(theme.small)
                    if !pipeline.jobs.isEmpty {
                        CIProgress(jobs: pipeline.jobs)
                        JobsView(client: monitor.client, jobs: pipeline.jobs) { job in Task { await monitor.retry(job) } }
                    }
                }
                .padding(theme.s3)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .overlay { RoundedRectangle(cornerRadius: theme.radius).strokeBorder(CIStatusPill.color(pipeline.status, theme).opacity(0.5), lineWidth: 1) }
            } else if let failure = monitor.failure {
                Text("Checks unavailable: \(failure)").font(theme.small).foregroundStyle(theme.textTertiary)
                    .lineLimit(2).textSelection(.enabled)
            }
        }
        .task(id: sha) { await monitor.show(sha) }
    }
}

/// Status as a tinted capsule with its icon and word, like GitLab's pipeline badges.
struct CIStatusPill: View {
    @Environment(\.theme) private var theme
    let status: CIStatus

    var body: some View {
        let color = Self.color(status, theme)
        HStack(spacing: theme.s1) {
            Image(systemName: Self.symbol(status)).font(.system(size: theme.iconSize - 1, weight: .semibold))
            Text(CIStatusIcon(status: status).label)
        }
        .font(theme.small.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, theme.s2).frame(height: 22)
        .background(color.opacity(0.14), in: Capsule())
        .overlay { Capsule().strokeBorder(color.opacity(0.5), lineWidth: 1) }
        .fixedSize()
        .accessibilityLabel("CI \(CIStatusIcon(status: status).label)")
    }

    static func symbol(_ status: CIStatus) -> String {
        switch status {
        case .success: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .running: "play.circle.fill"
        case .pending: "clock.fill"
        case .canceled: "slash.circle"
        case .skipped: "chevron.forward.2"
        case .manual: "gearshape"
        }
    }

    static func color(_ status: CIStatus, _ theme: Theme) -> Color {
        switch status {
        case .success: theme.diffAddedText
        case .failed: theme.diffRemovedText
        case .running: theme.accent
        case .pending: theme.synString
        default: theme.textTertiary
        }
    }
}

/// One bar split by job status, worst first, with the counts under it.
struct CIProgress: View {
    @Environment(\.theme) private var theme
    let jobs: [CIJob]

    var body: some View {
        let counts = Self.counts(jobs)
        VStack(alignment: .leading, spacing: theme.s1) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(counts, id: \.status) { c in
                        RoundedRectangle(cornerRadius: 2).fill(CIStatusPill.color(c.status, theme))
                            .frame(width: max(4, (geo.size.width - CGFloat(counts.count - 1) * 2) * CGFloat(c.count) / CGFloat(jobs.count)))
                    }
                }
            }
            .frame(height: 6)
            Text(counts.map { "\($0.count) \(CIStatusIcon(status: $0.status).label)" }.joined(separator: " · "))
                .font(theme.small).foregroundStyle(theme.textTertiary)
        }
        .accessibilityElement(children: .combine)
    }

    static func counts(_ jobs: [CIJob]) -> [(status: CIStatus, count: Int)] {
        Dictionary(grouping: jobs, by: \.status).map { ($0.key, $0.value.count) }.sorted { $0.status > $1.status }
    }

    static func headline(_ jobs: [CIJob], overall: CIStatus) -> String {
        let failed = jobs.filter { $0.status == .failed }.count
        switch overall {
        case .success: return "All checks have passed"
        case .failed: return failed > 0 ? "\(failed) of \(jobs.count) checks failed" : "Checks failed"
        case .running, .pending: return "\(jobs.filter { !$0.status.isActive }.count) of \(jobs.count) checks done"
        case .canceled: return "Checks were canceled"
        case .skipped: return "Checks were skipped"
        case .manual: return "Waiting for a manual action"
        }
    }
}

/// Jobs as clickable cards: one column per stage side by side (GitLab), or a single list (GitHub).
/// Clicking a finished job opens its log; hovering offers a retry and the browser.
struct JobsView: View {
    @Environment(\.theme) private var theme
    let client: CIClient
    let jobs: [CIJob]
    let retry: (CIJob) -> Void
    @State private var shownLog: CIJob?

    static let columnWidth: CGFloat = 200

    var body: some View {
        let stages = Self.stages(jobs)
        Group {
            if stages.count > 1 {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: theme.s3) {
                        ForEach(stages, id: \.name) { stage in
                            VStack(alignment: .leading, spacing: theme.s1) {
                                Text(stage.name.capitalized).font(theme.small.weight(.semibold)).foregroundStyle(theme.textSecondary)
                                    .padding(.horizontal, theme.s1).padding(.bottom, theme.s1)
                                ForEach(stage.jobs) { card($0) }
                            }
                            .frame(width: Self.columnWidth, alignment: .topLeading)
                        }
                    }
                    .padding(.bottom, theme.s1)
                }
            } else {
                VStack(alignment: .leading, spacing: theme.s1) { ForEach(jobs) { card($0) } }
            }
        }
        .sheet(item: $shownLog) { JobLogSheet(client: client, job: $0) }
    }

    private func card(_ job: CIJob) -> some View {
        JobRow(job: job, showLog: { shownLog = job }, retry: { retry(job) })
    }

    /// Stages in the order their first job appears.
    static func stages(_ jobs: [CIJob]) -> [(name: String, jobs: [CIJob])] {
        var order: [String] = []
        var byStage: [String: [CIJob]] = [:]
        for job in jobs {
            let stage = job.stage ?? ""
            if byStage[stage] == nil { order.append(stage) }
            byStage[stage, default: []].append(job)
        }
        return order.map { ($0, byStage[$0] ?? []) }
    }
}

private struct JobRow: View {
    @Environment(\.theme) private var theme
    let job: CIJob
    let showLog: () -> Void
    let retry: () -> Void
    @State private var hovering = false

    /// Logs exist only for finished jobs the provider runs itself.
    private var hasLog: Bool { job.isManaged && !job.status.isActive }

    var body: some View {
        HStack(spacing: theme.s2) {
            CIStatusIcon(status: job.status).frame(width: 14)
            Text(job.name).foregroundStyle(theme.textPrimary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if hovering {
                if hasLog { InlineIconButton(symbol: "arrow.clockwise", label: "Retry Job", action: retry) }
                if let url = job.url {
                    InlineIconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) }
                }
            } else if job.status == .running {
                TimelineView(.periodic(from: .now, by: 1)) { _ in duration }
            } else {
                duration
            }
        }
        .font(theme.small)
        .padding(.horizontal, theme.s2)
        .frame(height: 30)
        .background(hovering ? theme.hover : theme.fill, in: RoundedRectangle(cornerRadius: theme.radius))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1).fill(CIStatusPill.color(job.status, theme)).frame(width: 2).padding(.vertical, theme.s1)
        }
        .contentShape(Rectangle())
        .onTapGesture { if hasLog { showLog() } else if let url = job.url { NSWorkspace.shared.open(url) } }
        .onHover { hovering = $0 }
        .help(hasLog ? "\(job.name): \(CIStatusIcon(status: job.status).label). Click for its log" : "\(job.name): \(CIStatusIcon(status: job.status).label)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var duration: some View {
        if let seconds = job.duration {
            Text(Self.format(seconds)).font(theme.codeSmall).foregroundStyle(theme.textTertiary)
        }
    }

    /// "42s", "3m 05s", "1h 02m".
    static func format(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60)
    }
}

func formatDuration(_ seconds: TimeInterval) -> String { JobRow.format(seconds) }

/// The end of a job's log, as plain monospaced text.
struct JobLogSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let client: CIClient
    let job: CIJob
    @State private var text: String?
    @State private var failure: String?

    static let size = CGSize(width: 900, height: 600)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s3) {
                CIStatusIcon(status: job.status)
                Text(job.name).font(theme.title)
                Text("last \(CIClient.logTailLines) lines").font(theme.small).foregroundStyle(theme.textTertiary)
                Spacer(minLength: 0)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(theme.s4)
            ScrollView([.vertical, .horizontal]) {
                Group {
                    if let text {
                        Text(text).font(theme.codeSmall).foregroundStyle(theme.textPrimary).textSelection(.enabled)
                    } else if let failure {
                        Text(failure).foregroundStyle(theme.textTertiary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(theme.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .background(theme.surface)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(theme.surfaceRaised)
        .task {
            do { text = try await client.log(of: job) } catch { failure = error.localizedDescription }
        }
    }
}
