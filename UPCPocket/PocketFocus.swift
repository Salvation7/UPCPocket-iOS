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
        state.customMinutes = nil
        state.longBreakEvery = nil
        state.preset = preset
        state.round = 0
        persist()
    }

    fileprivate func edit(_ action: (inout PocketFocusState) -> Void) {
        action(&state)
        persist()
    }

    fileprivate func extend() {
        let now = Date()
        if !state.catchUp(at: now), var interval = state.interval {
            interval.remaining += 300
            interval.extra = (interval.extra ?? 0) + 300
            state.interval = interval
        }
        changed()
    }

    fileprivate func record(minutes: Int, ending: Date) {
        guard (1...1440).contains(minutes), ending <= Date() else { return }
        let seconds = minutes * 60
        let record = FocusRecord(phase: .study, startedAt: ending.addingTimeInterval(-Double(seconds)), endedAt: ending,
                                 seconds: seconds, completed: true, tag: state.selectedTag, manual: true)
        state.records.append(record)
        state.records.sort { $0.endedAt > $1.endedAt }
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
                if state.automaticBreak { breakEnd = end.addingTimeInterval(state.duration(state.nextBreak)) }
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
    @State private var manual = false
    @State private var tags = false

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
                HStack {
                    Picker("专注标签", selection: Binding(get: { store.state.selectedTag ?? "" }, set: { tag in store.edit { $0.selectedTag = tag.isEmpty ? nil : tag } })) {
                        Text("未分类").tag("")
                        ForEach(store.state.tags ?? [], id: \.self) { Text($0).tag($0) }
                    }.disabled(store.state.interval != nil)
                    Spacer()
                    Button("管理标签") { tags = true }.disabled(store.state.interval != nil)
                }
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
        .sheet(isPresented: $manual) { FocusManualEntry(store: store) }
        .sheet(isPresented: $tags) { FocusTagsView(store: store) }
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
                    if store.state.phase != .study {
                        Button("跳过") { store.finish() }.buttonStyle(.bordered)
                    }
                    Button("+5 分钟", action: store.extend).buttonStyle(.bordered)
                    if store.state.phase == .study {
                        Button("结束", action: store.finish)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("focus.finish")
                    }
                }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .campusCard()
    }

    private var summary: some View {
        let today = store.state.records.filter { $0.phase == .study && FocusStatistics.day($0.startedAt) == FocusStatistics.day(Date()) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("今日专注").font(.headline)
            Text(FocusStatistics.total(today))
                .font(.subheadline).foregroundStyle(CampusColors.muted)
            Button("补录专注") { manual = true }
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
                    ForEach(FocusPhase.allCases, id: \.self) { phase in
                        Stepper("\(phase.title) · \(Int(store.state.duration(phase)) / 60) 分钟", value: Binding(
                            get: { Int(store.state.duration(phase)) / 60 },
                            set: { minutes in store.edit { state in
                                var values = state.customMinutes ?? [:]
                                values[phase.rawValue] = minutes
                                state.customMinutes = values
                            } }), in: 1...240)
                    }.disabled(store.state.interval != nil)
                    Stepper("长休间隔 · \(store.state.longBreakEvery ?? store.state.preset.durations.every) 段", value: Binding(
                        get: { store.state.longBreakEvery ?? store.state.preset.durations.every },
                        set: { n in store.edit { $0.longBreakEvery = n } }), in: 1...20).disabled(store.state.interval != nil)


                }
                Section {
                    Toggle("专注结束后自动休息", isOn: Binding(get: { store.state.automaticBreak }, set: store.setAutomaticBreak))
                    Toggle("休息结束后自动专注", isOn: Binding(get: { store.state.automaticFocus == true }, set: { on in store.edit { $0.automaticFocus = on } }))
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
            FocusStatsSections(records: store.state.records)
            if store.state.records.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "timer", description: Text("结束计时后可在这里查看。"))
            }
            ForEach(store.state.records) { record in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text([record.phase.title, record.tag, record.manual == true ? "补录" : nil].compactMap { $0 }.joined(separator: " · ")).font(.headline)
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

private struct FocusManualEntry: View {
    @ObservedObject var store: PocketFocusStore
    @Environment(\.dismiss) private var dismiss
    @State private var end = Date()
    @State private var minutes = 25
    var body: some View {
        NavigationStack {
            Form {
                DatePicker("结束时间", selection: $end, in: ...Date())
                Stepper("时长 · \(minutes) 分钟", value: $minutes, in: 1...1440)
                Text("标签 · " + (store.state.selectedTag ?? "未分类"))
            }.navigationTitle("补录专注").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { store.record(minutes: minutes, ending: end); dismiss() } }
            }
        }
    }
}

private struct FocusTagsView: View {
    @ObservedObject var store: PocketFocusStore
    @State private var name = ""
    @State private var original: String?
    @Environment(\.dismiss) private var dismiss
    private var value: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        NavigationStack {
            Form {
                TextField("标签名", text: $name)
                Button(original == nil ? "新建" : "保存改名") {
                    let text = value
                    store.edit { state in
                        var tags = state.tags ?? []
                        if let original, let index = tags.firstIndex(of: original) {
                            tags[index] = text
                            if state.selectedTag == original { state.selectedTag = text }
                        } else { tags.append(text) }
                        state.tags = tags
                    }
                    name = ""; original = nil
                }.disabled(value.isEmpty || value.count > 40 || (store.state.tags ?? []).contains(value))
                ForEach(store.state.tags ?? [], id: \.self) { tag in
                    Button(tag) { name = tag; original = tag }.swipeActions {
                        Button("删除", role: .destructive) {
                            store.edit { state in
                                state.tags?.removeAll { $0 == tag }
                                if state.selectedTag == tag { state.selectedTag = nil }
                            }
                            if original == tag { original = nil; name = "" }
                        }
                    }
                }
            }.navigationTitle("管理标签").toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct FocusStatsSections: View {
    let records: [FocusRecord]
    @State private var selected: Date?
    private let cal = FocusStatistics.calendar
    private func streak(_ values: [Date: [FocusRecord]], today: Date) -> Int {
        let days = Set(values.filter { $0.value.contains(where: \.completed) }.keys)
        var day = today
        if !days.contains(day) { day = cal.date(byAdding: .day, value: -1, to: day) ?? today }
        var count = 0
        while days.contains(day), let previous = cal.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = previous
        }
        return count
    }
    var body: some View {
        let today = FocusStatistics.day(Date())
        let studies = records.filter { $0.phase == .study }
        let byDay = Dictionary(grouping: studies) { FocusStatistics.day($0.startedAt) }
        Section("学习统计 · 每日凌晨四时起算") {
            LabeledContent("今日", value: FocusStatistics.total(byDay[today] ?? []))
            ForEach([Calendar.Component.weekOfYear, .month, .year], id: \.self) { period in
                let range = cal.dateInterval(of: period, for: today)
                let items = studies.filter { range?.contains(FocusStatistics.day($0.startedAt)) == true }
                LabeledContent(period == .year ? "本年" : period == .month ? "本月" : "本周", value: FocusStatistics.total(items))
            }
            LabeledContent("累计", value: FocusStatistics.total(studies))
            LabeledContent("连续打卡", value: "\(streak(byDay, today: today)) 天")
        }
        Section("最近十二周") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(-83...0, id: \.self) { offset in
                    if let day = cal.date(byAdding: .day, value: offset, to: today) {
                        let seconds = byDay[day]?.reduce(0) { $0 + $1.seconds } ?? 0
                        Button { selected = day } label: {
                            RoundedRectangle(cornerRadius: 4).fill(CampusColors.accent.opacity(seconds == 0 ? 0.1 : min(1, 0.35 + Double(seconds) / 10800))).frame(height: 16)
                        }.buttonStyle(.plain).accessibilityLabel(day.formatted(date: .abbreviated, time: .omitted) + " · " + FocusStatistics.total(byDay[day] ?? []))
                    }
                }
            }
            if let selected { LabeledContent(selected.formatted(date: .abbreviated, time: .omitted), value: FocusStatistics.total(byDay[selected] ?? [])) }
        }
        let groups = Dictionary(grouping: studies) { $0.tag ?? "未分类" }
        if !groups.isEmpty {
            Section("按标签") { ForEach(groups.keys.sorted(), id: \.self) { tag in LabeledContent(tag, value: FocusStatistics.total(groups[tag] ?? [])) } }
        }
    }
}
