import SwiftUI

struct CampusServicesView: View {
    @Binding var learningPlatformsPinned: Bool

    var body: some View {
        List {
            NavigationLink {
                LearningPlatformsView(isPinned: $learningPlatformsPinned)
            } label: {
                Label("学习平台", systemImage: "graduationcap")
            }
            .accessibilityIdentifier("learning-platforms")

            NavigationLink {
                CampusDirectoryView()
            } label: {
                Label("校园通讯录", systemImage: "person.crop.rectangle")
            }
            .accessibilityIdentifier("campus-directory")
        }
        .navigationTitle("校园服务")
    }
}

struct LearningPlatformsView: View {
    @Binding var isPinned: Bool

    var body: some View {
        List {
            Section {
                Toggle("固定到首页", isOn: $isPinned)
                    .accessibilityIdentifier("pin-learning-platforms")
            } footer: {
                Text("课程平台的登录在各自的网页内完成。")
            }

            ForEach(Self.groups.indices, id: \.self) { index in
                Section {
                    ForEach(Self.groups[index]) { entry in
                        if let url = URL(string: entry.address) {
                            Link(destination: url) {
                                HStack {
                                    Text(entry.title)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.footnote)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityIdentifier("learning-link-\(entry.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("学习平台")
    }

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let address: String
    }

    // Catalog follows the public links in Android UPC Pocket v2.1.0.
    private static let groups: [[Entry]] = [
        [
            Entry(id: "zhidao", title: "知到（智慧树）", address: "https://passport.zhihuishu.com/login"),
            Entry(id: "weizhen", title: "惟真学堂", address: "https://upcwzedu.zhihuishu.com/")
        ],
        [
            Entry(id: "yuketang", title: "雨课堂", address: "https://www.yuketang.cn/web")
        ],
        [
            Entry(id: "ketangpai", title: "课堂派", address: "https://www.ketangpai.com/")
        ],
        [
            Entry(id: "upc", title: "石大云课堂", address: "https://learn.upc.edu.cn/meol/index.do"),
            Entry(
                id: "upc-help",
                title: "校外访问帮助",
                address: "https://appnic.upc.edu.cn/_s457/2026/0107/c25391a278495/page.psp"
            )
        ]
    ]
}
