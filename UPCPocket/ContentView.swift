import SwiftUI

struct ContentView: View {
    @AppStorage("step1.overlay-install-check") private var updateCheckEnabled = false

    private let buildNumber =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    var body: some View {
        NavigationStack {
            Form {
                Text(verbatim: "构建号 \(buildNumber)")
                    .monospacedDigit()
                    .accessibilityIdentifier("build-number")

                Toggle("覆盖安装测试", isOn: $updateCheckEnabled)
                    .accessibilityIdentifier("update-check-toggle")
            }
            .navigationTitle("UPC Pocket")
        }
    }
}
