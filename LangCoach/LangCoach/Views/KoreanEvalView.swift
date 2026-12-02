import SwiftUI
import SwiftData

/// "Korean check": runs the fixed Korean test set against the active provider
/// and compares recent runs side by side. Opened from Settings → Tools.
struct KoreanEvalView: View {
    static let windowID = "korean-eval"

    @Environment(Coach.self) private var coach
    @Query(sort: \StudyDocument.importedAt, order: .reverse) private var documents: [StudyDocument]
    @State private var runner = KoreanEvalRunner.shared
    @State private var selectedRunID: EvalRun.ID?
    @State private var copied = false

    /// The two most recent Library notes with bolded text — bold is the answer
    /// key for the "Your lessons" check.
    private var lessonCases: [KoreanEval.Case] {
        let lessons = documents.lazy.compactMap { doc -> (title: String, annotated: String)? in
            guard let data = doc.formattedData,
                  let annotated = DocumentImporter.boldAnnotatedText(fromRTF: data),
                  !KoreanEval.boldKeys(in: annotated).isEmpty else { return nil }
            return (doc.title, annotated)
        }
        return KoreanEval.lessonCases(Array(lessons.prefix(2)))
    }

    /// Free OpenRouter models share a small daily cap (~50 requests without credit).
    private var usesFreeQuota: Bool {
        coach.providerKind == .openrouter && (coach.model.hasSuffix(":free") || coach.quickModel.hasSuffix(":free"))
    }

    private var plannedCount: Int { runner.isRunning ? runner.total : KoreanEval.cases.count + lessonCases.count }

    private var shownRuns: [EvalRun] {
        (runner.current.map { [$0] } ?? []) + runner.runs
    }

    private var selectedRun: EvalRun? {
        shownRuns.first { $0.id == selectedRunID } ?? shownRuns.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if shownRuns.isEmpty {
                emptyState
            } else {
                comparison
                Divider()
                detail
            }
        }
        #if os(macOS)
        .padding(20)
        #else
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .macFrame(minWidth: 760, minHeight: 620)
        .navigationTitle("Korean check")
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        #if os(macOS)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Korean check").font(.title2.weight(.semibold))
                testingLine
            }
            Spacer()
            runControls
        }
        #else
        // iPhone: the title is in the nav bar; controls go under the description.
        VStack(alignment: .leading, spacing: 10) {
            testingLine
            HStack(spacing: 12) { runControls }
        }
        #endif
        if usesFreeQuota && !runner.isRunning {
            Label("This uses about \(plannedCount) requests. Free OpenRouter models allow about 50 a day, so the check may stop partway and use up today's free requests.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.warning)
        }
    }

    private var testingLine: some View {
        Text("Testing \(coach.providerKind.displayName) · \(coach.providerKind == .apple ? "on-device" : "\(coach.model) / \(coach.quickModel)"). Switch providers in Settings to compare.")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var runControls: some View {
        if runner.isRunning {
            ProgressView(value: Double(runner.completed), total: Double(max(plannedCount, 1)))
                .frame(width: 140)
            Text("\(runner.completed)/\(plannedCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("Stop") { runner.cancel() }
        } else {
            Button {
                selectedRunID = nil
                runner.start(coach: coach, extra: lessonCases)
            } label: {
                Label("Run \(plannedCount) tests", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!coach.isReady)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist").font(.largeTitle).foregroundStyle(.secondary)
            Text("Test a model on real study tasks").font(.headline)
            Text("Runs \(plannedCount) Korean checks — dictionary forms (including irregulars), grading right and wrong translations, lesson grammar like -길래, vocab extraction, translations, practice sentences, and texting replies. Your two most recent lessons with bold text are included too: the check makes sure their study memory keeps everything your tutor bolded. Takes a few minutes. Switch providers in Settings and run again to compare.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            if !coach.isReady {
                Text("Set up a provider first.").font(.callout).foregroundStyle(Theme.warning)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Comparison grid

    private var comparison: some View {
        let runs = Array(shownRuns.prefix(4))
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(runs) { run in
                        Button {
                            selectedRunID = run.id
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(run.provider).font(.caption.weight(.semibold))
                                Text(run.provider == LLMProviderKind.apple.displayName ? "on-device" : run.quickModel)
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 6)
                            .background(run.id == selectedRun?.id ? Theme.accent.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(KoreanEval.Category.allCases, id: \.self) { category in
                    GridRow {
                        Text(category.rawValue).font(.callout)
                        ForEach(runs) { run in scoreCell(run.score(category)) }
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("Overall").font(.callout.weight(.semibold))
                    ForEach(runs) { run in
                        scoreCell((run.passed, run.results.count)).fontWeight(.semibold)
                    }
                }
                GridRow {
                    Text("Seconds per request").font(.caption).foregroundStyle(.secondary)
                    ForEach(runs) { run in
                        Text(String(format: "%.1f", run.averageSeconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func scoreCell(_ s: (passed: Int, total: Int)) -> Text {
        guard s.total > 0 else { return Text("—").foregroundColor(.secondary) }
        let ratio = Double(s.passed) / Double(s.total)
        let color: Color = ratio >= 0.85 ? Theme.success : ratio >= 0.6 ? Theme.warning : Theme.danger
        return Text("\(s.passed)/\(s.total)").font(.callout.monospacedDigit()).foregroundColor(color)
    }

    // MARK: - Run detail

    @ViewBuilder
    private var detail: some View {
        if let run = selectedRun {
            #if os(macOS)
            HStack {
                Text(run.title).font(.headline).lineLimit(1)
                Text(run.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                runActions(run)
            }
            #else
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(run.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(run.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) { runActions(run) }
            }
            #endif
            results(run)
        }
    }

    @ViewBuilder
    private func runActions(_ run: EvalRun) -> some View {
        if copied {
            Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(Theme.success)
        }
        Button {
            Platform.copyToClipboard(run.markdown)
            copied = true
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        } label: {
            Label("Copy report", systemImage: "doc.on.doc")
        }
        .help("Copies a Markdown report with every output, for a tutor to review")
        if runner.runs.contains(where: { $0.id == run.id }) {
            Button(role: .destructive) {
                runner.delete(run)
                selectedRunID = nil
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete this run")
        }
    }

    private func results(_ run: EvalRun) -> some View {
        List(run.results) { r in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(r.passed ? Theme.success : Theme.danger)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(r.category.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(r.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(r.output.isEmpty ? "—" : r.output)
                        .font(.callout)
                        .textSelection(.enabled)
                    if !r.detail.isEmpty {
                        Text(r.detail).font(.caption).foregroundStyle(Theme.danger)
                    }
                }
                Spacer()
                Text(String(format: "%.1fs", r.seconds))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
        .listStyle(.inset)
    }
}
