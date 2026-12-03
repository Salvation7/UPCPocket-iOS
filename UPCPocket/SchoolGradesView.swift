import SwiftUI

struct SchoolGradesView: View {
    @ObservedObject private var session = CampusReadSession.grades
    @ObservedObject private var school = CampusIdentity.shared
    @State private var options: [SchoolGrades.Term] = []
    @State private var term: SchoolGrades.Term?
    @State private var results: [SchoolGrades.Course]?
    @State private var refresh = UUID()
    @State private var activeGeneration: UUID?
    @State private var loadedIndexRevision: UUID?
    @State private var signIn = false
    @State private var official = false
    @State private var busy = false
    @State private var message: String?

    private struct Selection: Equatable {
        let generation: UUID
        let refresh: UUID
        let term: SchoolGrades.Term?
    }

    private var selection: Selection { Selection(generation: session.generation, refresh: refresh, term: term) }

    var body: some View {
        List {
            if session.loggedIn {
                if activeGeneration == session.generation, !options.isEmpty {
                    Picker("学期", selection: $term) {
                        ForEach(options, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    if let results {
                        Section("课程成绩") {
                            if results.isEmpty { Text("本学期暂无成绩记录") }
                            ForEach(results) { course in
                                VStack(alignment: .leading, spacing: 6) {
                                    LabeledContent(course.name, value: course.score ?? "待出分")
                                    let details = [course.credits.map { "\($0.formatted()) 学分" }, course.nature, course.exam].compactMap { $0 }
                                    if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
                Button("教务同步") { refresh = UUID() }.disabled(busy)
            } else {
                Button("登录学校查询成绩") { signIn = true }
                    .disabled(session.reconnecting)
                    .accessibilityIdentifier("grades.sign-in")
                if school.login != nil {
                    Button("重试学校会话") { session.retrySchoolLogin(); refresh = UUID() }
                        .disabled(session.reconnecting)
                }
            }
            if busy || session.reconnecting { ProgressView("正在读取成绩") }
            if let message = message ?? session.reconnectMessage { Text(message).foregroundStyle(.secondary) }
            Button("打开校方成绩页", systemImage: "globe") { official = true }
        }
        .navigationTitle("成绩与学分")
        .task(id: selection) { await load(selection) }
        .sheet(isPresented: $signIn) {
            CampusServiceSignIn(session: session, entry: SchoolGrades.login, verify: Self.verify,
                               shouldVerify: SchoolGrades.isPage)
        }
        .sheet(isPresented: $official) { CampusSchoolPage(entry: SchoolGrades.page, title: "校方成绩查询") }
    }

    private static func verify(_ candidate: CampusReadSession) async throws {
        _ = try await loadIndex(from: candidate)
    }

    private static func loadIndex(from session: CampusReadSession) async throws -> SchoolGrades.Index {
        do {
            return try SchoolGrades.index(await session.read(SchoolGrades.indexPath, referer: SchoolGrades.page))
        } catch SchoolGrades.Failure.login { throw CampusOnlineFailure.login }
        catch SchoolGrades.Failure.invalid { throw CampusOnlineFailure.changed }
        catch SchoolGrades.Failure.unavailable { throw CampusOnlineFailure.unavailable }
    }

    private func load(_ key: Selection) async {
        results = nil
        message = nil
        guard session.loggedIn else {
            busy = false
            options = []
            activeGeneration = nil
            await session.reuseSchoolLogin(entry: SchoolGrades.login, verify: Self.verify, shouldVerify: SchoolGrades.isPage)
            return
        }

        busy = true
        defer { if key == selection { busy = false } }
        do {
            if activeGeneration != key.generation || loadedIndexRevision != key.refresh {
                let index = try await Self.loadIndex(from: session)
                try Task.checkCancellation()
                guard key == selection else { return }
                activeGeneration = key.generation
                loadedIndexRevision = key.refresh
                options = index.terms
                if key.term.map(index.terms.contains) != true {
                    term = index.current ?? index.terms.first
                    return
                }
            }
            guard let term = key.term else { return }
            let data = try await session.read(SchoolGrades.gradesPath, form: term.form, referer: SchoolGrades.page)
            let courses = try SchoolGrades.courses(data)
            try Task.checkCancellation()
            if key == selection { results = courses }
        } catch {
            guard !Task.isCancelled, key == selection else { return }
            switch error {
            case CampusOnlineFailure.login, SchoolGrades.Failure.login:
                session.end()
            case SchoolGrades.Failure.invalid:
                message = CampusOnlineFailure.changed.localizedDescription
            case let failure as CampusOnlineFailure:
                message = failure.localizedDescription
            default:
                message = CampusOnlineFailure.unavailable.localizedDescription
            }
        }
    }
}
