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

/// The commit's pipeline in the detail pane, only when it had one: overall status, then each job with its duration, log and retry.
struct ChecksView: View {
    @Environment(\.theme) private var theme
    let monitor: CIMonitor
    let sha: String
    @State private var shownLog: CIJob?

    var body: some View {
        // A stack, not a Group: an empty Group is no view at all, and its `.task` would never run.
        VStack(alignment: .leading, spacing: 0) {
            if let pipeline = monitor.pipelines[sha] {
                VStack(alignment: .leading, spacing: theme.s1) {
                    HStack(spacing: theme.s2) {
                        CIStatusIcon(status: pipeline.status)
                        Text("Checks · \(pipeline.jobs.count)")
                        Spacer(minLength: 0)
                        if let url = pipeline.url {
                            Button("Open Pipeline") { NSWorkspace.shared.open(url) }.buttonStyle(.plain).foregroundStyle(theme.accent)
                        }
                    }
                    .font(theme.small).foregroundStyle(theme.textTertiary)
                    .padding(.horizontal, theme.s2).padding(.bottom, theme.s1)
                    ForEach(pipeline.jobs) { job in
                        JobRow(job: job, showLog: { shownLog = job }, retry: { Task { await monitor.retry(job) } })
                    }
                }
            } else if let failure = monitor.failure {
                Text("Checks unavailable: \(failure)").font(theme.small).foregroundStyle(theme.textTertiary)
                    .lineLimit(2).textSelection(.enabled)
            }
        }
        .task(id: sha) { await monitor.show(sha) }
        .sheet(item: $shownLog) { JobLogSheet(monitor: monitor, job: $0) }
    }
}

private struct JobRow: View {
    @Environment(\.theme) private var theme
    let job: CIJob
    let showLog: () -> Void
    let retry: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.s2) {
            CIStatusIcon(status: job.status).frame(width: 14)
            if let stage = job.stage { Text(stage).foregroundStyle(theme.textTertiary).lineLimit(1) }
            Text(job.name).foregroundStyle(theme.textSecondary).lineLimit(1)
            Spacer(minLength: 0)
            if hovering {
                // Logs and reruns exist only for finished jobs the provider runs itself.
                if job.isManaged && !job.status.isActive {
                    InlineIconButton(symbol: "doc.text", label: "Show Log", action: showLog)
                    InlineIconButton(symbol: "arrow.clockwise", label: "Retry Job", action: retry)
                }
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
        .frame(height: theme.treeFileHeight)
        .background(hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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

/// The end of a job's log, as plain monospaced text.
private struct JobLogSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let monitor: CIMonitor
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
            do { text = try await monitor.log(of: job) } catch { failure = error.localizedDescription }
        }
    }
}
