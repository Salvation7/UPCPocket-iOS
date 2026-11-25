import SwiftUI

@MainActor
final class PocketFocusStore: ObservableObject {
    @Published fileprivate private(set) var state: PocketFocusState
    @Published fileprivate var notificationIssue: String?
    private let defaults: UserDefaults
    private let key = "pocket.focus.v1"
    private var wakeUp: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PocketFocusState.self, from: $0) }
            ?? PocketFocusState()
        refresh()
    }

    fileprivate func refresh() {
        if state.catchUp(at: Date()) { persist() }
        arrangeWakeUp()
        updateAlerts(prompt: false, clearDelivered: false)
    }

    fileprivate func choose(_ phase: FocusPhase) {
        guard state.interval == nil else { return }
        state.phase = phase
        persist()
    }

    fileprivate func setPreset(_ preset: FocusPreset) {
        guard state.interval == nil else { return }
        state.preset = preset
        state.round = 0
        persist()
    }

    fileprivate func setAutomaticBreak(_ enabled: Bool) {
        state.automaticBreak = enabled
        persist()
        updateAlerts(prompt: false)
    }

    fileprivate func setAlerts(_ enabled: Bool) {
        state.alertsEnabled = enabled
        notificationIssue = nil
        persist()
        updateAlerts(prompt: enabled)
    }

    fileprivate func start() {
        guard state.start(at: Date()) else { return }
        changed(prompt: state.alertsEnabled)
    }

    fileprivate func pause() {
        guard state.pause(at: Date()) else { return }
        changed()
    }

    fileprivate func finish() {
        let now = Date()
        if !state.catchUp(at: now) { state.recordEnd(at: now, completed: false) }
        changed()
    }

    private func changed(prompt: Bool = false) {
        persist()
        arrangeWakeUp()
        updateAlerts(prompt: prompt)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }

    private func arrangeWakeUp() {
        wakeUp?.cancel()
        guard let end = state.interval?.end else { wakeUp = nil; return }
        wakeUp = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            self?.refresh()
        }
    }

    private func updateAlerts(prompt: Bool, clearDelivered: Bool = true) {
        // Pre-schedule both endpoints because iOS may suspend the process for
        // the whole study/break cycle. Separate identifiers survive the transition.
        var studyEnd: Date?
        var breakEnd: Date?
        if state.alertsEnabled, let end = state.interval?.end {
            if state.phase == .study {
                studyEnd = end
                if state.automaticBreak { breakEnd = end.addingTimeInterval(state.preset.seconds(for: state.nextBreak)) }
            } else { breakEnd = end }
        }
        let issue: (String) -> Void = { [weak self] in self?.notificationIssue = $0 }
        PocketLocalAlerts.shared.replace("focus.study", at: studyEnd, title: "专注时间到",
                                         body: "起来活动一下，休息片刻。", requestPermission: prompt,
                                         clearDelivered: clearDelivered, onIssue: issue)
        PocketLocalAlerts.shared.replace("focus.rest", at: breakEnd, title: "休息结束",
                                         body: "准备好后，可以开始下一次专注。", requestPermission: prompt,
                                         clearDelivered: clearDelivered, onIssue: issue)
    }
}

struct PocketFocusView: View {
    @EnvironmentObject private var tasks: PocketTaskStore
    @AppStorage("pocket.todoPlacement") private var placement = "课表"
    @ObservedObject var store: PocketFocusStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("专注").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { showSettings = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("计时设置")
                }
                Picker("计时模式", selection: Binding(get: { store.state.phase }, set: store.choose)) {
                    ForEach(FocusPhase.allCases, id: \.self) { phase in Text(phase.title).tag(phase) }
                }
                .pickerStyle(.segmented)
                .disabled(store.state.interval != nil)
                timerCard
                if placement == "专注" { PocketTaskSummary(store: tasks) }
                summary
                if let issue = store.notificationIssue {
                    Text(issue).font(.footnote).foregroundStyle(CampusColors.muted)
                }
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showSettings) { PocketFocusSettings(store: store) }
        .onAppear { store.refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { store.refresh() } }
    }

    private var timerCard: some View {
        VStack(spacing: 18) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let state = store.state
                let remaining = state.interval?.remaining(at: context.date) ?? state.length
                let seconds = Int(ceil(remaining))
                ZStack {
                    Circle().strokeBorder(CampusColors.border, lineWidth: 8)
                    Circle().inset(by: 4)
                        .trim(from: 0, to: CGFloat(min(1, max(0, 1 - remaining / state.length))))
                        .stroke(CampusColors.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 6) {
                        Text(state.phase.title).font(.subheadline).foregroundStyle(CampusColors.muted)
                        Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                            .accessibilityIdentifier("focus.clock")
                        if let interval = state.interval, interval.runningSince == nil {
                            Text("已暂停").font(.caption)
                        }
                    }
                }
                .frame(width: 186, height: 186)
            }
            HStack(spacing: 12) {
                if store.state.interval?.runningSince != nil {
                    Button { store.pause() } label: { Label("暂停", systemImage: "pause.fill") }
                        .accessibilityIdentifier("focus.pause")
                        .buttonStyle(.borderedProminent)
                } else {
                    Button { store.start() } label: {
                        Label(store.state.interval == nil ? "开始\(store.state.phase.title)" : "继续",
                              systemImage: "play.fill")
                    }
                    .accessibilityIdentifier("focus.start")
                    .buttonStyle(.borderedProminent)
                }
                if store.state.interval != nil {
                    Button("结束", action: store.finish)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("focus.finish")
                }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .campusCard()
    }

    private var summary: some View {
        let today = store.state.records.filter { $0.phase == .study && Calendar.current.isDateInToday($0.endedAt) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("今日专注").font(.headline)
            Text("\(today.reduce(0) { $0 + $1.seconds } / 60) 分钟 · \(today.count) 段")
                .font(.subheadline).foregroundStyle(CampusColors.muted)
            NavigationLink {
                PocketFocusHistory(store: store).toolbar(.visible, for: .navigationBar)
            } label: {
                Label("专注记录", systemImage: "clock.arrow.circlepath").frame(minHeight: 44)
            }
            .accessibilityIdentifier("focus.history")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .campusCard()
    }
}

private struct PocketFocusSettings: View {
    @ObservedObject var store: PocketFocusStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("时长") {
                    Picker("预设", selection: Binding(get: { store.state.preset }, set: store.setPreset)) {
                        ForEach(FocusPreset.allCases, id: \.self) { preset in Text(preset.title).tag(preset) }
                    }
                    .disabled(store.state.interval != nil)
                    let durations = store.state.preset.durations
                    Text("每完成 \(durations.every) 段专注，长休息 \(durations.longBreak) 分钟。").font(.footnote)
                }
                Section {
                    Toggle("专注结束后自动休息", isOn: Binding(get: { store.state.automaticBreak }, set: store.setAutomaticBreak))
                    Toggle("计时结束时通知我", isOn: Binding(get: { store.state.alertsEnabled }, set: store.setAlerts))
                    if let issue = store.notificationIssue { Text(issue).font(.footnote) }
                }
            }
            .navigationTitle("计时设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

private struct PocketFocusHistory: View {
    @ObservedObject var store: PocketFocusStore

    var body: some View {
        List {
            if store.state.records.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "timer", description: Text("结束计时后可在这里查看。"))
            }
            ForEach(store.state.records) { record in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(record.phase.title).font(.headline)
                        Spacer()
                        Text(record.seconds < 60 ? "\(record.seconds) 秒" : "\(record.seconds / 60) 分钟")
                    }
                    Text("\(record.endedAt.formatted(date: .abbreviated, time: .shortened)) · \(record.completed ? "已完成" : "提前结束")")
                        .font(.caption).foregroundStyle(CampusColors.muted)
                }
            }
        }
        .navigationTitle("专注记录")
        .navigationBarTitleDisplayMode(.inline)
    }
}
