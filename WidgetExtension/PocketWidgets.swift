import SwiftUI
import WidgetKit

private struct PocketWidgetEntry: TimelineEntry {
    let date: Date
    let kind: PocketWidgetKind
    let snapshot: PocketWidgetSnapshot?
    let sharingAvailable: Bool
}

private struct PocketWidgetProvider: TimelineProvider {
    let kind: PocketWidgetKind

    func placeholder(in context: Context) -> PocketWidgetEntry {
        .init(date: Date(), kind: kind, snapshot: nil, sharingAvailable: true)
    }
    func getSnapshot(in context: Context, completion: @escaping (PocketWidgetEntry) -> Void) {
        completion(.init(date: Date(), kind: kind, snapshot: PocketWidgetBridge.read(kind), sharingAvailable: PocketWidgetBridge.available))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PocketWidgetEntry>) -> Void) {
        let now = Date()
        let cal = PocketWidgetBridge.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let value = PocketWidgetBridge.read(kind)
        let available = PocketWidgetBridge.available
        var updates = Set([now, tomorrow])
        for item in value?.lines ?? [] {
            let times = kind == .tasks ? [item.day] : [item.start, item.end]
            for case let time? in times where time > now && time < tomorrow { updates.insert(time) }
        }
        let entries = updates.sorted().map { PocketWidgetEntry(date: $0, kind: kind, snapshot: value, sharingAvailable: available) }
        completion(.init(entries: entries, policy: .atEnd))
    }
}

private struct PocketWidgetView: View {
    let entry: PocketWidgetEntry
    @Environment(\.widgetFamily) private var family
    private var rows: Int { family == .systemLarge ? 7 : family == .systemMedium ? 3 : 2 }
    private var cal: Calendar { PocketWidgetBridge.calendar }

    private func dateText(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = cal
        formatter.timeZone = cal.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(entry.kind.title, systemImage: entry.kind.symbol).font(.subheadline.weight(.semibold))
                Spacer()
                if entry.kind == .today || entry.kind == .week {
                    Text(dateText(entry.date, "M/d")).font(.caption)
                }
            }.foregroundStyle(.teal)
            if let snapshot = entry.snapshot {
                content(snapshot)
                Spacer(minLength: 0)
                Text("更新 " + dateText(snapshot.updated, "M/d HH:mm")).font(.caption2).foregroundStyle(.secondary)
            } else {
                Spacer(minLength: 2)
                Text(entry.sharingAvailable ? "打开应用查看或同步" : "打开应用查看").font(.callout)
                if !entry.sharingAvailable { Text("当前安装未启用共享容器").font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .widgetURL(entry.kind.link)
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
    @ViewBuilder private func content(_ snapshot: PocketWidgetSnapshot) -> some View {
        switch entry.kind {
        case .today:
            if snapshot.coveredDays.contains(where: { cal.isDate($0, inSameDayAs: entry.date) }) {
                let items = snapshot.lines.filter { $0.day.map { cal.isDate($0, inSameDayAs: entry.date) } == true }
                let remaining = items.filter { $0.end.map { $0 > entry.date } ?? true }
                if remaining.isEmpty { Text(items.isEmpty ? "今日无课" : "今日课程已结束").font(.headline) }
                ForEach(Array(remaining.prefix(rows).enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.bold()).lineLimit(1)
                        if let detail = item.detail { Text(detail).font(.caption2).lineLimit(1).foregroundStyle(.secondary) }
                    }
                }
            } else { Text("今日课表尚未同步").font(.headline) }
        case .week:
            let day = cal.startOfDay(for: entry.date)
            let weekday = cal.component(.weekday, from: day)
            let start = cal.date(byAdding: .day, value: 1 - weekday, to: day)!
            let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
            if !days.contains(where: { snapshot.coveredDays.contains($0) }) {
                Text("本周课表尚未同步").font(.headline)
            } else {
                HStack(spacing: 2) {
                    ForEach(days, id: \.self) { date in
                        let count = snapshot.lines.filter { $0.day == date }.count
                        VStack(spacing: 3) {
                            Text(dateText(date, "EE")).font(.system(size: 10))
                            Text(snapshot.coveredDays.contains(date) ? String(count) : "–").font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(cal.isDate(date, inSameDayAs: day) ? Color.teal.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        .accessibilityLabel("\(dateText(date, "EEEE"))，" + (snapshot.coveredDays.contains(date) ? "\(count) 门课" : "未同步"))
                    }
                }
                if family != .systemSmall {
                    let items = snapshot.lines.filter { $0.day.map { days.contains($0) && $0 >= day } ?? false }
                    ForEach(Array(items.prefix(family == .systemLarge ? 6 : 2).enumerated()), id: \.offset) { _, item in
                        Text((item.day.map { dateText($0, "EE") + " " } ?? "") + item.title)
                            .font(.caption).lineLimit(1)
                    }
                }
            }
        case .tasks:
            Text(snapshot.total == 0 ? "暂无待办" : "\(snapshot.total) 项待办").font(.headline)
            ForEach(Array(snapshot.lines.prefix(rows).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 4) {
                    Text(item.title).font(.caption).lineLimit(1)
                    if let date = item.day {
                        Spacer(minLength: 0)
                        Text(dateText(date, "M/d")).font(.caption2).foregroundStyle(date < entry.date ? Color.orange : Color.secondary)
                    }
                }
            }
        case .power, .balance:
            Spacer(minLength: 0)
            Text(snapshot.lines.first?.title ?? "尚未同步").font(.title.bold()).minimumScaleFactor(0.65).lineLimit(1)
        }
    }
}

private protocol WidgetDefinition { static var kind: PocketWidgetKind { get } }
private enum TodayWidget: WidgetDefinition { static let kind = PocketWidgetKind.today }
private enum WeekWidget: WidgetDefinition { static let kind = PocketWidgetKind.week }
private enum TasksWidget: WidgetDefinition { static let kind = PocketWidgetKind.tasks }
private enum PowerWidget: WidgetDefinition { static let kind = PocketWidgetKind.power }
private enum BalanceWidget: WidgetDefinition { static let kind = PocketWidgetKind.balance }

private struct CampusWidget<Definition: WidgetDefinition>: Widget {
    private var kind: PocketWidgetKind { Definition.kind }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind.identifier, provider: PocketWidgetProvider(kind: kind)) { entry in
            PocketWidgetView(entry: entry)
        }
        .configurationDisplayName(kind.title)
        .description("显示 UPC Pocket 最近同步的" + kind.title + "，轻点查看详情。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct PocketWidgetCollection: WidgetBundle {
    var body: some Widget {
        CampusWidget<TodayWidget>()
        CampusWidget<WeekWidget>()
        CampusWidget<TasksWidget>()
        CampusWidget<PowerWidget>()
        CampusWidget<BalanceWidget>()
    }
}
