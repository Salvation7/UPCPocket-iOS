import SwiftUI
import UIKit

struct CampusDirectoryView: View {
    @State private var query = ""
    @State private var selectedCampus: DirectoryCampus?

    var body: some View {
        List {
            if let directory = CampusDirectory.bundled {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("搜索单位、办事事项、地址或电话", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .accessibilityLabel("搜索通讯录")
                            .accessibilityIdentifier("campus-directory-search")
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("清除搜索")
                        }
                    }
                    Picker("校区", selection: $selectedCampus) {
                        Text("全部").tag(DirectoryCampus?.none)
                        ForEach(DirectoryCampus.allCases, id: \.self) { campus in
                            Text(campus.title).tag(Optional(campus))
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("campus-directory-filter")
                }

                let groups = directory.groups(matching: query, campus: selectedCampus)
                if groups.isEmpty {
                    ContentUnavailableView(
                        "未找到匹配的窗口",
                        systemImage: "magnifyingglass",
                        description: Text("可以更换关键词或选择其他校区。")
                    )
                }
                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.offices) { entry in
                            NavigationLink {
                                DirectoryOfficeDetail(office: entry.office, unit: group.name)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.office.name)
                                    Text(entry.office.location ?? entry.office.category)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("directory-office-\(entry.id)")
                        }
                    }
                }
            } else {
                ContentUnavailableView("无法读取通讯录", systemImage: "book.closed")
            }
        }
        .navigationTitle("校园通讯录")
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct DirectoryOfficeDetail: View {
    let office: DirectoryOffice
    let unit: String

    var body: some View {
        List {
            Section("办事信息") {
                LabeledContent("所属单位", value: unit)
                LabeledContent("业务类别", value: office.category)
                if let location = office.location {
                    LabeledContent("地点", value: location)
                        .textSelection(.enabled)
                }
                if let target = office.mapTarget {
                    NavigationLink("在校园地图查看") { CampusMapView(campusID: target.campus, placeID: target.placeId) }
                }
                if let duties = office.duties { Text(duties) }
            }
            if let topics = office.consultations, !topics.isEmpty {
                Section("可咨询事项") {
                    ForEach(topics, id: \.self) { Text($0) }
                }
            }
            if let phones = office.phones, !phones.isEmpty {
                Section("联系电话") {
                    ForEach(phones, id: \.self) { phone in
                        if let url = phone.dialURL {
                            Link(destination: url) {
                                LabeledContent(phone.label ?? "办公电话", value: phone.number)
                            }
                            .accessibilityIdentifier("directory-phone-\(phone.digits)")
                            .contextMenu {
                                Button("复制号码", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = phone.number
                                }
                            }
                        } else {
                            LabeledContent(phone.label ?? "办公电话", value: phone.number)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            if let email = office.email {
                Section("电子邮箱") { Text(email).textSelection(.enabled) }
            }
            if let checkedOn = office.checkedOn {
                Section { LabeledContent("资料核对日期", value: checkedOn) }
            }
        }
        .navigationTitle(office.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum DirectoryCampus: String, CaseIterable, Decodable {
    case tangdaowan = "tdw"
    case guzhenkou = "gzk"

    var title: String {
        switch self {
        case .tangdaowan: "唐岛湾"
        case .guzhenkou: "古镇口"
        }
    }
}

private struct DirectoryUnit: Decodable {
    let id: String
    let name: String
    let aliases: [String]?
    let introduction: String?
}

private struct DirectoryOffice: Decodable, Identifiable {
    let id: String
    struct MapTarget: Decodable { let campus: String; let placeId: String }
    let mapTarget: MapTarget?
    let unitId: String
    let name: String
    let category: String
    let campus: DirectoryCampus?
    let address: String?
    let region: String?
    let duties: String?
    let consultations: [String]?
    let phones: [DirectoryPhone]?
    let email: String?
    let checkedOn: String?

    var location: String? {
        let components = [campus?.title, region, address].compactMap { $0 }
        var parts: [String] = []
        for component in components where !component.isEmpty {
            // Some source addresses already include the campus or region.
            parts.removeAll { component.contains($0) }
            parts.append(component)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct DirectoryPhone: Decodable, Hashable {
    let label: String?
    let number: String

    var digits: String {
        number.filter { !$0.isWhitespace && $0 != "-" }
    }

    var dialURL: URL? {
        guard digits.range(of: #"^\+?[0-9]{4,15}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return URL(string: "tel:\(digits)")
    }
}

private struct DirectoryEntry: Identifiable {
    let office: DirectoryOffice
    let searchText: String
    var id: String { office.id }
}

private struct DirectoryGroup: Identifiable {
    let id: String
    let name: String
    let offices: [DirectoryEntry]
}

private struct CampusDirectory {
    private struct Records: Decodable {
        let units: [DirectoryUnit]
        let offices: [DirectoryOffice]
    }

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "campus_directory", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode(Records.self, from: data) else {
            return nil
        }
        return Self(records: records)
    }()

    private let index: [DirectoryGroup]

    private init(records: Records) {
        let offices = Dictionary(grouping: records.offices, by: \.unitId)
        index = records.units.map { unit in
            var unitTerms = [unit.name] + (unit.aliases ?? [])
            if let introduction = unit.introduction { unitTerms.append(introduction) }
            let entries = (offices[unit.id] ?? []).map { office in
                var terms = unitTerms + [office.name, office.category]
                terms += [office.campus?.title, office.region, office.address, office.duties, office.email]
                    .compactMap { $0 }
                terms += office.consultations ?? []
                for phone in office.phones ?? [] {
                    terms.append(phone.number)
                    if let label = phone.label { terms.append(label) }
                }
                return DirectoryEntry(office: office, searchText: terms.map(Self.normalize).joined(separator: " "))
            }
            return DirectoryGroup(id: unit.id, name: unit.name, offices: entries)
        }
    }

    func groups(matching query: String, campus: DirectoryCampus?) -> [DirectoryGroup] {
        let terms = query.split(whereSeparator: \.isWhitespace)
            .map { Self.normalize(String($0)) }
            .filter { !$0.isEmpty }
        return index.compactMap { group in
            let matches = group.offices.filter { entry in
                (campus == nil || entry.office.campus == campus)
                    && terms.allSatisfy { entry.searchText.contains($0) }
            }
            guard !matches.isEmpty else { return nil }
            return DirectoryGroup(id: group.id, name: group.name, offices: matches)
        }
    }

    private static func normalize(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}
