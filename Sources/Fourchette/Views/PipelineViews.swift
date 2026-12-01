import AppKit
import GitKit
import SwiftUI

/// Recent pipelines (GitHub: workflow runs), newest first, as GitLab's pipeline table:
/// status with duration and age, the pipeline and its commit, who ran it, its stages, then actions.
struct PipelineListView: View {
    @Environment(\.theme) private var theme
    @Bindable var model: PipelinesModel
    @State private var width: CGFloat = 800

    static let statusWidth: CGFloat = 120
    static let actorWidth: CGFloat = 64
    static let stagesWidth: CGFloat = 132
    static let actionsWidth: CGFloat = 64
    /// Below this the "Created by" column steps aside.
    static let actorMinWidth: CGFloat = 720

    var body: some View {
        let showsActor = width >= Self.actorMinWidth
        VStack(spacing: 0) {
            HStack(spacing: theme.s1) {
                pill("All", symbol: "tray.full", on: !model.failedOnly) { model.failedOnly = false }
                    .help("Every recent pipeline")
                pill("Failed", symbol: "xmark.circle", on: model.failedOnly) { model.failedOnly = true }
                    .help("Only the failed ones")
                Spacer(minLength: 0)
                if model.isLoading { ProgressView().controlSize(.small) }
                IconButton(symbol: "arrow.clockwise", label: "Refresh") { model.reload() }
            }
            .padding(.horizontal, theme.s3)
            .frame(height: 40)
            HStack(spacing: theme.s3) {
                Text("Status").frame(width: Self.statusWidth, alignment: .leading)
                Text("Pipeline").frame(maxWidth: .infinity, alignment: .leading)
                if showsActor { Text("Created by").frame(width: Self.actorWidth, alignment: .leading) }
                Text("Stages").frame(width: Self.stagesWidth, alignment: .leading)
                Text("Actions").frame(width: Self.actionsWidth, alignment: .trailing)
            }
            .font(theme.small.weight(.semibold)).foregroundStyle(theme.textSecondary)
            .padding(.horizontal, theme.s3).frame(height: 30)
            .overlay(alignment: .bottom) { Divider() }
            .overlay(alignment: .top) { Divider() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.runs.isEmpty && !model.isLoading {
                        Text(model.failure ?? "No pipelines").font(theme.small).foregroundStyle(theme.textTertiary)
                            .textSelection(.enabled).padding(theme.s4)
                    }
                    ForEach(model.runs) { run in
                        PipelineRow(model: model, run: run, selected: model.selected == run.id, showsActor: showsActor)
                            .onAppear { model.loadJobs(of: run) }
                        Divider()
                    }
                }
                .padding(.bottom, theme.s4)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: ObjectIdentifier(model)) { await model.stayLive() }
    }

    private func pill(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(theme.small)
                .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
                .padding(.horizontal, theme.s2).frame(height: 24)
                .background(on ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct PipelineRow: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    let run: CIRun
    let selected: Bool
    let showsActor: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: theme.s3) {
            VStack(alignment: .leading, spacing: theme.s1) {
                CIStatusPill(status: run.status)
                if let seconds = run.duration { Label(formatDuration(seconds), systemImage: "timer") }
                if let date = run.createdAt { Label(RelativeDate.short(date), systemImage: "calendar") }
            }
            .font(theme.small).foregroundStyle(theme.textTertiary)
            .frame(width: PipelineListView.statusWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: theme.s1) {
                Text("#\(run.number)").foregroundStyle(theme.accent)
                Text(PipelineHeader.title(run)).foregroundStyle(theme.textPrimary).lineLimit(1)
                HStack(spacing: theme.s1) {
                    if !run.ref.isEmpty { Chip(text: run.ref, symbol: "arrow.triangle.branch") }
                    Chip(text: String(run.sha.prefix(8)), symbol: "smallcircle.filled.circle")
                }
                if let event = run.event { Tag(text: event.replacingOccurrences(of: "_", with: " ")) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsActor {
                Group {
                    if let actor = run.actor { Avatar(name: actor, email: actor, size: 24).help(actor) } else { Color.clear }
                }
                .frame(width: PipelineListView.actorWidth, height: 24, alignment: .leading)
            }
            StageDots(jobs: model.jobsByRun[run.id], overall: run.status)
                .frame(width: PipelineListView.stagesWidth, alignment: .leading)
            HStack(spacing: 0) {
                if model.busy == "cancel:\(run.id)" || model.busy == "retry:\(run.id)" {
                    ProgressView().controlSize(.small).frame(width: 30)
                } else if run.status.isActive {
                    IconButton(symbol: "stop.circle", label: "Cancel Pipeline") { Task { await model.cancel(run) } }
                } else if run.status == .failed || run.status == .canceled {
                    IconButton(symbol: "arrow.clockwise", label: "Retry Failed Jobs") { Task { await model.retry(run) } }
                }
                if let url = run.url { IconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) } }
            }
            .frame(width: PipelineListView.actionsWidth, alignment: .trailing)
            .disabled(model.busy != nil)
        }
        .font(theme.body)
        .padding(.horizontal, theme.s3).padding(.vertical, theme.s3)
        .background(selected ? theme.selection : hovering ? theme.hover : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(theme.accent).frame(width: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selected = run.id }
        .onHover { hovering = $0 }
        .contextMenu { PipelineMenu(model: model, run: run) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// GitLab's mini pipeline graph: one status circle per stage, joined by a line. Faded until the jobs have loaded.
private struct StageDots: View {
    @Environment(\.theme) private var theme
    let jobs: [CIJob]?
    let overall: CIStatus

    static let size: CGFloat = 18

    var body: some View {
        let stages = jobs.map { JobsView.stages($0).map { (name: $0.name, status: $0.jobs.map(\.status).max() ?? .skipped) } }
            ?? [(name: "", status: overall)]
        HStack(spacing: 0) {
            ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                if i > 0 { Rectangle().fill(theme.fill).frame(width: 6, height: 2) }
                Image(systemName: CIStatusPill.symbol(stage.status))
                    .font(.system(size: Self.size - 4))
                    .foregroundStyle(CIStatusPill.color(stage.status, theme))
                    .frame(width: Self.size, height: Self.size)
                    .help(stage.name.isEmpty ? CIStatusIcon(status: stage.status).label : "\(stage.name): \(CIStatusIcon(status: stage.status).label)")
            }
        }
        .opacity(jobs == nil ? 0.5 : 1)
        .padding(.top, 2)
    }
}

/// Monospaced ref or sha on a faint background, as GitLab shows them.
private struct Chip: View {
    @Environment(\.theme) private var theme
    let text: String
    let symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(theme.codeSmall).foregroundStyle(theme.textSecondary).lineLimit(1)
            .padding(.horizontal, theme.s1).frame(height: 18)
            .background(theme.fill, in: RoundedRectangle(cornerRadius: theme.radiusSmall))
    }
}

private struct Tag: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        Text(text).font(theme.small).foregroundStyle(theme.accent)
            .padding(.horizontal, 6).frame(height: 18)
            .background(theme.accentTint, in: Capsule())
    }
}

private struct PipelineMenu: View {
    let model: PipelinesModel
    let run: CIRun

    var body: some View {
        if run.status.isActive {
            Button("Cancel") { Task { await model.cancel(run) } }
        } else if run.status == .failed || run.status == .canceled {
            Button("Retry Failed Jobs") { Task { await model.retry(run) } }
        }
        if let url = run.url {
            Divider()
            Button("Open in Browser") { NSWorkspace.shared.open(url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}

/// The selected pipeline, as GitLab's pipeline page: header and actions, then its graph, its jobs, or its failed jobs.
struct PipelineDetailView: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    @State private var tab = Tab.graph

    enum Tab { case graph, jobs, failed }

    var body: some View {
        if let run = model.selectedRun {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.s5) {
                    PipelineHeader(model: model, run: run)
                    let jobs = model.jobs ?? []
                    let failed = jobs.filter { $0.status == .failed }
                    HStack(spacing: theme.s4) {
                        tabButton("Pipeline", count: nil, symbol: "point.3.connected.trianglepath.dotted", .graph)
                        tabButton("Jobs", count: model.jobs?.count, symbol: "list.bullet", .jobs)
                        if !failed.isEmpty { tabButton("Failed Jobs", count: failed.count, symbol: "xmark.circle", .failed) }
                        Spacer(minLength: 0)
                    }
                    .overlay(alignment: .bottom) { Divider() }
                    if let loaded = model.jobs {
                        if loaded.isEmpty {
                            Text("No jobs").foregroundStyle(theme.textTertiary)
                        } else {
                            switch tab {
                            case .graph:
                                CIProgress(jobs: loaded)
                                PipelineGraph(model: model, jobs: loaded)
                            case .jobs: JobsTable(model: model, jobs: loaded)
                            case .failed: JobsTable(model: model, jobs: failed)
                            }
                        }
                    } else if let failure = model.jobsFailure {
                        Text(failure).font(theme.small).foregroundStyle(theme.textTertiary).textSelection(.enabled)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(theme.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(run.id)
        } else {
            Text(model.failure ?? "No pipeline selected").font(theme.small).foregroundStyle(theme.textTertiary)
                .textSelection(.enabled).padding(theme.s6).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tabButton(_ title: String, count: Int?, symbol: String, _ value: Tab) -> some View {
        Button { tab = value } label: {
            HStack(spacing: theme.s1) {
                Image(systemName: symbol).font(.system(size: theme.iconSize))
                Text(title)
                if let count {
                    Text("\(count)").font(theme.small).padding(.horizontal, 6).frame(height: theme.badgeHeight)
                        .background(theme.fill, in: Capsule())
                }
            }
            .foregroundStyle(tab == value ? theme.textPrimary : theme.textTertiary)
            .padding(.bottom, theme.s2)
            .overlay(alignment: .bottom) { Rectangle().fill(tab == value ? theme.accent : .clear).frame(height: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }
}

/// One column per stage, its jobs as pills, columns joined by a line: GitLab's pipeline graph.
/// GitHub jobs have no stage and land in a single "Jobs" column.
private struct PipelineGraph: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    let jobs: [CIJob]
    @State private var shownLog: CIJob?

    static let columnWidth: CGFloat = 210

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(JobsView.stages(jobs).enumerated()), id: \.offset) { i, stage in
                    if i > 0 {
                        Rectangle().fill(theme.fill).frame(width: theme.s5, height: 2).padding(.top, 44)
                    }
                    VStack(alignment: .leading, spacing: theme.s2) {
                        Text(stage.name.isEmpty ? "Jobs" : stage.name.capitalized)
                            .font(theme.small.weight(.semibold)).foregroundStyle(theme.textSecondary)
                            .padding(.leading, theme.s2).frame(height: 20)
                        ForEach(stage.jobs) { JobPill(model: model, job: $0) { shownLog = $0 } }
                    }
                    .padding(theme.s2)
                    .frame(width: Self.columnWidth, alignment: .topLeading)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                }
            }
            .padding(.bottom, theme.s2)
        }
        .sheet(item: $shownLog) { JobLogSheet(client: model.client, job: $0) }
    }
}

/// A job as a rounded pill: status, name, and a retry that turns into a spinner while it runs.
private struct JobPill: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    let job: CIJob
    let showLog: (CIJob) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.s2) {
            Image(systemName: CIStatusPill.symbol(job.status)).foregroundStyle(CIStatusPill.color(job.status, theme))
            Text(job.name).lineLimit(1).truncationMode(.middle).foregroundStyle(theme.textPrimary)
            Spacer(minLength: 0)
            JobRetry(model: model, job: job, visible: hovering)
        }
        .font(theme.small)
        .padding(.leading, theme.s2).padding(.trailing, theme.s1)
        .frame(height: 30)
        .background(hovering ? theme.selection : theme.fill, in: Capsule())
        .overlay { Capsule().strokeBorder(CIStatusPill.color(job.status, theme).opacity(0.35), lineWidth: 1) }
        .contentShape(Capsule())
        .onTapGesture { openJob(job, showLog: showLog) }
        .onHover { hovering = $0 }
        .help("\(job.name): \(CIStatusIcon(status: job.status).label)\(job.duration.map { " in \(formatDuration($0))" } ?? ""). Click for its log")
        .accessibilityAddTraits(.isButton)
    }
}

/// Retry for a finished job, a spinner while its retry runs.
private struct JobRetry: View {
    let model: PipelinesModel
    let job: CIJob
    let visible: Bool

    var body: some View {
        if model.busy == "job:\(job.id)" {
            ProgressView().controlSize(.mini)
        } else if visible && job.isManaged && !job.status.isActive {
            InlineIconButton(symbol: "arrow.clockwise", label: "Retry Job") { Task { await model.retry(job) } }
                .disabled(model.busy != nil)
        }
    }
}

@MainActor private func openJob(_ job: CIJob, showLog: (CIJob) -> Void) {
    if job.isManaged && !job.status.isActive { showLog(job) } else if let url = job.url { NSWorkspace.shared.open(url) }
}

/// GitLab's Jobs tab: status, name, stage, duration, actions; a click opens the log.
private struct JobsTable: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    let jobs: [CIJob]
    @State private var shownLog: CIJob?
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s3) {
                Text("Status").frame(width: 100, alignment: .leading)
                Text("Job").frame(maxWidth: .infinity, alignment: .leading)
                Text("Stage").frame(width: 90, alignment: .leading)
                Text("Duration").frame(width: 70, alignment: .trailing)
                Color.clear.frame(width: 44)
            }
            .font(theme.small.weight(.semibold)).foregroundStyle(theme.textSecondary)
            .padding(.horizontal, theme.s2).frame(height: 28)
            Divider()
            ForEach(jobs) { job in
                HStack(spacing: theme.s3) {
                    CIStatusPill(status: job.status).frame(width: 100, alignment: .leading)
                    Text(job.name).foregroundStyle(theme.textPrimary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(job.stage ?? "–").foregroundStyle(theme.textTertiary).lineLimit(1).frame(width: 90, alignment: .leading)
                    Text(job.duration.map(formatDuration) ?? "–").font(theme.codeSmall).foregroundStyle(theme.textTertiary)
                        .frame(width: 70, alignment: .trailing)
                    HStack(spacing: 0) {
                        JobRetry(model: model, job: job, visible: true)
                        if let url = job.url { InlineIconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) } }
                    }
                    .frame(width: 44, alignment: .trailing)
                }
                .font(theme.small)
                .padding(.horizontal, theme.s2).frame(height: 36)
                .background(hovered == job.id ? theme.hover : .clear)
                .contentShape(Rectangle())
                .onTapGesture { openJob(job) { shownLog = $0 } }
                .onHover { hovered = $0 ? job.id : (hovered == job.id ? nil : hovered) }
                .help("Click for the log of \(job.name)")
                Divider()
            }
        }
        .sheet(item: $shownLog) { JobLogSheet(client: model.client, job: $0) }
    }
}

private struct PipelineHeader: View {
    @Environment(\.theme) private var theme
    let model: PipelinesModel
    let run: CIRun

    static func title(_ run: CIRun) -> String {
        [run.workflow, run.title].compactMap { $0 }.joined(separator: " · ").nonEmpty ?? "Pipeline #\(run.number)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s3) {
            HStack(alignment: .firstTextBaseline, spacing: theme.s2) {
                (Text(Self.title(run)) + Text("  #\(run.number)").foregroundStyle(theme.textTertiary))
                    .font(theme.title).textSelection(.enabled)
                Spacer(minLength: theme.s2)
                if let url = run.url {
                    IconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) }
                }
            }
            HStack(spacing: theme.s2) {
                CIStatusPill(status: run.status)
                Text(byline).font(theme.small).foregroundStyle(theme.textSecondary).lineLimit(2).textSelection(.enabled)
            }
            HStack(spacing: theme.s2) {
                if run.status.isActive {
                    LoadingButton(title: "Cancel Pipeline", loading: model.busy == "cancel:\(run.id)") { await model.cancel(run) }
                        .help("Stop every job still running or waiting")
                } else if run.status == .failed || run.status == .canceled {
                    LoadingButton(title: "Retry Failed Jobs", loading: model.busy == "retry:\(run.id)", prominent: true) { await model.retry(run) }
                        .help("Run the failed and canceled jobs again")
                }
            }
            .disabled(model.busy != nil)
        }
    }

    private var byline: String {
        var parts: [String] = []
        if let actor = run.actor { parts.append("by \(actor)") }
        if !run.ref.isEmpty { parts.append("on \(run.ref)") }
        parts.append(String(run.sha.prefix(8)))
        if let event = run.event { parts.append(event.replacingOccurrences(of: "_", with: " ")) }
        if let date = run.createdAt { parts.append("started \(RelativeDate.short(date))") }
        if let seconds = run.duration { parts.append(run.status.isActive ? "running for \(formatDuration(seconds))" : "took \(formatDuration(seconds))") }
        return parts.joined(separator: " · ")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
