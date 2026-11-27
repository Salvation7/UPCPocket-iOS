import SwiftUI
import UIKit

struct CampusSportsView: View {
    @Environment(\.openURL) private var openURL
    let pool: Bool
    @State private var unavailable = false
    @State private var copied = false
    @State private var platform = false
    private let website = URL(string: "https://isports.upc.edu.cn/")!
    private var information: URL {
        pool ? URL(string: "https://news.upc.edu.cn/info/1432/114958.htm")! : URL(string: "https://sports.upc.edu.cn/2023/0606/c7678a405213/page.htm")!
    }
    private let account = "中国石油大学体育场馆"
    var body: some View {
        List {
            Section {
                Button { platform = true } label: { Label("打开学校体育平台", systemImage: "sportscourt") }
                CampusBrowserLink(url: information) { Label(pool ? "游泳馆介绍" : "场馆使用规定", systemImage: "info.circle") }
            }
            Section(pool ? "微信 · 游泳馆预定" : "微信 · 场地预定") {
                Text("在微信搜索公众号“中国石油大学体育场馆”，点底部“场地预定”，再选“" + (pool ? "游泳馆预定" : "场地预定") + "”，查看场次并确认预约。")
                Button("复制公众号名并打开微信") {
                    UIPasteboard.general.string = account
                    copied = true
                    if let url = URL(string: "weixin://") { openURL(url) { unavailable = !$0 } }
                }
                if unavailable { Text("未能打开微信。公众号名称已复制，可手动搜索。") }
                else if copied { Text("已复制公众号名称。") }
            }
        }.navigationTitle(pool ? "游泳馆预约" : "体育馆预约").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $platform) { CampusSchoolPage(entry: website, title: "校园体育综合管理平台") }
    }
}
