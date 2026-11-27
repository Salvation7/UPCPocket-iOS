import SwiftUI
import UserNotifications

// Each identifier has its own queue. An edit made while iOS is showing the
// permission sheet must supersede the original request, including an in-flight add.
@MainActor
final class PocketLocalAlerts {
    static let shared = PocketLocalAlerts()
    private let center = UNUserNotificationCenter.current()
    private var jobs: [String: (id: UUID, task: Task<Void, Never>)] = [:]

    func replace(_ key: String, at date: Date?, title: String = "", body: String = "",
                 requestPermission: Bool = false, clearDelivered: Bool = true,
                 onIssue: @escaping (String) -> Void = { _ in }) {
        // Returning from the permission sheet also activates the scene. Keep the
        // explicit user edit in flight instead of replacing it with a silent refresh.
        if !clearDelivered && jobs[key] != nil { return }
        let previous = jobs[key]?.task
        previous?.cancel()
        let id = UUID()
        let task = Task {
            await previous?.value
            defer {
                if jobs[key]?.id == id { jobs.removeValue(forKey: key) }
            }
            guard !Task.isCancelled else { return }
            if clearDelivered {
                center.removePendingNotificationRequests(withIdentifiers: [key])
                center.removeDeliveredNotifications(withIdentifiers: [key])
            }
            guard let date, date > Date() else {
                if !clearDelivered {
                    // Leave an alarm which is firing at this exact transition to iOS.
                    let requests = await center.pendingNotificationRequests()
                    guard !Task.isCancelled else { return }
                    if let pending = requests.first(where: { $0.identifier == key }),
                       let trigger = pending.trigger as? UNTimeIntervalNotificationTrigger,
                       (trigger.nextTriggerDate()?.timeIntervalSinceNow ?? 0) > 1 {
                        center.removePendingNotificationRequests(withIdentifiers: [key])
                    }
                }
                return
            }
            let status = await center.notificationSettings().authorizationStatus
            guard !Task.isCancelled else { return }
            do {
                var allowed = status == .authorized || status == .provisional || status == .ephemeral
                if status == .notDetermined && requestPermission {
                    allowed = try await center.requestAuthorization(options: [.alert, .sound])
                }
                guard !Task.isCancelled else { return }
                guard allowed else {
                    center.removePendingNotificationRequests(withIdentifiers: [key])
                    if requestPermission { onIssue("请在系统设置中允许 UPC Pocket 发送通知。") }
                    return
                }
                let interval = date.timeIntervalSinceNow
                guard interval > 0 else {
                    center.removePendingNotificationRequests(withIdentifiers: [key])
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
                try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
            } catch {
                if !Task.isCancelled { onIssue("系统未能设置提醒。请检查通知设置后重试。") }
            }
        }
        jobs[key] = (id, task)
    }
}

struct PocketTask: Codable, Identifiable {
    var id = UUID()
    var title = ""
    var createdAt = Date()
    var deadline: Date?
    var reminder: Date?
    var completedAt: Date?
    var completed: Bool { completedAt != nil }
}

@MainActor
final class PocketTaskStore: ObservableObject {
    @Published private(set) var tasks: [PocketTask]
    @Published var notificationIssue: String?
    private let defaults: UserDefaults
    private let key = "pocket.tasks.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tasks = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([PocketTask].self, from: $0) } ?? []
        restoreUpcomingReminders()
        PocketWidgetBridge.publishTasks(pending)
    }

    var pending: [PocketTask] {
        tasks.filter { !$0.completed }.sorted { lhs, rhs in
            if lhs.deadline != rhs.deadline {
                return (lhs.deadline ?? .distantFuture) < (rhs.deadline ?? .distantFuture)
            }
            if lhs.deadline == nil && lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    var completed: [PocketTask] {
        tasks.filter(\.completed).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    func save(_ task: PocketTask) {
        var updated = task
        updated.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.title.isEmpty else { return }
        if let index = tasks.firstIndex(where: { $0.id == updated.id }) { tasks[index] = updated }
        else { tasks.append(updated) }
        persist()
        schedule(updated, prompt: updated.reminder != nil && !updated.completed)
    }

    func toggle(_ task: PocketTask) {
        guard var current = tasks.first(where: { $0.id == task.id }) else { return }
        current.completedAt = current.completed ? nil : Date()
        save(current)
    }

    func remove(_ task: PocketTask) {
        tasks.removeAll { $0.id == task.id }
        persist()
        PocketLocalAlerts.shared.replace("task.\(task.id)", at: nil)
    }

    func restoreUpcomingReminders() {
        for task in tasks where !task.completed && (task.reminder ?? .distantPast) > Date() {
            schedule(task, prompt: false, clearDelivered: false)
        }
        // If the process exited between saving a deletion and cancelling its
        // system alarm, remove that orphan on launch. Read current tasks after
        // the await so a newly created reminder is never cancelled by this pass.
        Task {
            let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let enabled = Set(tasks.filter { !$0.completed && $0.reminder != nil }.map { "task.\($0.id)" })
            for request in pending where request.identifier.hasPrefix("task.") && !enabled.contains(request.identifier) {
                PocketLocalAlerts.shared.replace(request.identifier, at: nil)
            }
        }
    }

    private func persist() {
        PocketWidgetBridge.publishTasks(pending)
        if let data = try? JSONEncoder().encode(tasks) { defaults.set(data, forKey: key) }
    }

    private func schedule(_ task: PocketTask, prompt: Bool, clearDelivered: Bool = true) {
        PocketLocalAlerts.shared.replace("task.\(task.id)", at: task.completed ? nil : task.reminder,
                                        title: "待办提醒", body: task.title,
                                        requestPermission: prompt, clearDelivered: clearDelivered) { [weak self] issue in
            self?.notificationIssue = issue
        }
    }
}

struct PocketTaskSummary: View {
    @ObservedObject var store: PocketTaskStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink {
                PocketTasksView(store: store).toolbar(.visible, for: .navigationBar)
            } label: {
                HStack {
                    Text("待办").font(.headline)
                    Spacer()
                    Text("全部待办").font(.subheadline)
                    Image(systemName: "chevron.right").font(.caption)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("task.open")
            if store.pending.isEmpty {
                Text("暂无待办").font(.subheadline).foregroundStyle(CampusColors.muted)
            } else {
                ForEach(store.pending.prefix(2)) { task in
                    HStack(spacing: 8) {
                        PocketTaskCheck(task: task) { store.toggle(task) }
                        PocketTaskLabel(task: task)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .campusCard()
    }
}

private struct PocketTaskLabel: View {
    let task: PocketTask
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: task.title).strikethrough(task.completed)
            if let due = task.deadline {
                Label("截止 \(due.formatted(date: .abbreviated, time: .shortened))", systemImage: "calendar")
                    .font(.caption).foregroundStyle(!task.completed && due < Date() ? Color.red : CampusColors.muted)
            }
            if let reminder = task.reminder, !task.completed {
                Label("提醒 \(reminder.formatted(date: .abbreviated, time: .shortened))", systemImage: "bell")
                    .font(.caption).foregroundStyle(CampusColors.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PocketTaskCheck: View {
    let task: PocketTask
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                .font(.title3).frame(width: 44, height: 44)
                .foregroundStyle(CampusColors.accent)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(task.completed ? "标为未完成" : "标为完成")，\(task.title)")
        .accessibilityIdentifier("task.toggle.\(task.title)")
    }
}

struct PocketTasksView: View {
    @ObservedObject var store: PocketTaskStore
    @State private var editor: PocketTask?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if let issue = store.notificationIssue {
                Section {
                    Label(issue, systemImage: "bell.slash")
                    Button("知道了") { store.notificationIssue = nil }
                }
            }
            if store.tasks.isEmpty {
                ContentUnavailableView("暂无待办", systemImage: "checklist",
                                       description: Text("点右上角的加号添加待办。"))
            } else {
                if !store.pending.isEmpty { Section("待完成") { rows(store.pending) } }
                if !store.completed.isEmpty { Section("已完成") { rows(store.completed) } }
            }
        }
        .navigationTitle("待办")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editor = PocketTask() } label: { Label("添加待办", systemImage: "plus") }
                    .accessibilityIdentifier("task.add")
            }
        }
        .sheet(item: $editor) { task in
            PocketTaskEditor(task: task, existing: store.tasks.contains { $0.id == task.id }, save: store.save)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.restoreUpcomingReminders() }
        }
    }

    private func rows(_ tasks: [PocketTask]) -> some View {
        ForEach(tasks) { task in
            HStack(spacing: 8) {
                PocketTaskCheck(task: task) { store.toggle(task) }
                Button { editor = task } label: { PocketTaskLabel(task: task).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(CampusColors.text)
                    .accessibilityIdentifier("task.edit.\(task.title)")
            }
            .swipeActions {
                Button("删除", role: .destructive) { store.remove(task) }
            }
        }
    }
}

private struct PocketTaskEditor: View {
    let original: PocketTask
    let existing: Bool
    let save: (PocketTask) -> Void
    @State private var title: String
    @State private var hasDeadline: Bool
    @State private var deadline: Date
    @State private var hasReminder: Bool
    @State private var reminder: Date
    @Environment(\.dismiss) private var dismiss

    init(task: PocketTask, existing: Bool, save: @escaping (PocketTask) -> Void) {
        self.original = task
        self.existing = existing
        self.save = save
        let hourLater = Date().addingTimeInterval(3600)
        _title = State(initialValue: task.title)
        _hasDeadline = State(initialValue: task.deadline != nil)
        _deadline = State(initialValue: task.deadline ?? hourLater)
        _hasReminder = State(initialValue: task.reminder != nil)
        _reminder = State(initialValue: task.reminder ?? hourLater)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("事项") {
                    TextField("待办名称", text: $title)
                        .accessibilityIdentifier("task.title")
                }
                Section {
                    Toggle("设置截止时间", isOn: $hasDeadline)
                    if hasDeadline { DatePicker("截止时间", selection: $deadline) }
                }
                Section {
                    Toggle("设置提醒", isOn: $hasReminder)
                    if hasReminder {
                        DatePicker("提醒时间", selection: $reminder)
                        if invalidReminder { Text("请选择将来的提醒时间。").foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle(existing ? "编辑待办" : "添加待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var task = original
                        task.title = title
                        task.deadline = hasDeadline ? deadline : nil
                        task.reminder = hasReminder ? reminder : nil
                        save(task)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || invalidReminder)
                    .accessibilityIdentifier("task.save")
                }
            }
        }
    }

    private var invalidReminder: Bool {
        hasReminder && reminder <= Date() && reminder != original.reminder
    }
}
