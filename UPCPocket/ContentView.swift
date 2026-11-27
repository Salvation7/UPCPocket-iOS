import SwiftUI

struct ContentView: View {
    @AppStorage("step1.overlay-install-check") private var updateCheckEnabled = false
    @AppStorage("services.learning-platforms.pinned") private var learningPlatformsPinned = false

    private let buildNumber =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    var body: some View {
        NavigationStack {
            Form {
                if learningPlatformsPinned {
                    Section("常用服务") {
                        NavigationLink {
                            LearningPlatformsView(isPinned: $learningPlatformsPinned)
                        } label: {
                            Label("学习平台", systemImage: "graduationcap")
                        }
                        .accessibilityIdentifier("pinned-learning-platforms")
                    }
                }

                Section {
                    NavigationLink {
                        CampusServicesView(learningPlatformsPinned: $learningPlatformsPinned)
                    } label: {
                        Label("校园服务", systemImage: "building.columns")
                    }
                    .accessibilityIdentifier("campus-services")
                }

                Section("自测") {
                    Text(verbatim: "构建号 \(buildNumber)")
                        .monospacedDigit()
                        .accessibilityIdentifier("build-number")

                    Toggle("覆盖安装测试", isOn: $updateCheckEnabled)
                        .accessibilityIdentifier("update-check-toggle")
                }
            }
            .navigationTitle("UPC Pocket")
        }
    }
}
