import SwiftUI
import UIKit

struct CampusSportsView: View {
    @Environment(\.openURL) private var openURL
    let pool: Bool
    @State private var unavailable = false
    @State private var copied = false
    private let account = "中国石油大学体育场馆"
    var body: some View {
        List {
            Section(pool ? "唐岛湾游泳馆" : "体育馆") {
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
    }
}
