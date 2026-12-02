import Foundation

/// 唐岛湾宿舍电费查询（`dfcz.upc.edu.cn`，ASP.NET WebForms）的页面契约。
///
/// 与上游 Android 版（dlam12138/UPCPocket `feature/power`）对齐的真实请求链（只读）：
///
///  1. `GET /ShiYou/Default.aspx`：必须带 `code` 查询参数，否则 302 回微信 OAuth；
///     服务端并不校验它（`code=0`、`code=app` 都能拿到查询表单），表单里带
///     `__VIEWSTATE` / `__VIEWSTATEGENERATOR` / `__EVENTVALIDATION` 与楼号下拉。
///  2. `POST /ShiYou/Default.aspx`，`lou=<楼号>`、`yonghu=<房间号>`、`chaxun=查询`
///     ＋上面三个隐藏字段：返回同一页面。
///  3. 命中唯一房间时，页面里出现
///     `<table id="yongdianGrid">…当前剩余电量:</span></td><td>17.34度</td>…`；
///     命中多个房间时改为 `yonghuGridView` 候选表（系统编号／楼号／房间号）＋“选择”按钮。
///
/// 网络请求只读取电量（度）与候选房间。充值预览使用本地规则，不执行写操作。
/// 学校页面自己的字段叫“当前剩余电量”，所以界面必须写“剩余电量”，不能改写成金额余额。
enum NativePowerProtocol {
    static let host = "http://dfcz.upc.edu.cn"
    static let pagePath = "/ShiYou/Default.aspx"

    /// 服务端不校验该参数，但缺省时会 302 到微信 OAuth；用一个固定占位值走正常页面。
    static let neutralCode = "0"

    /// 响应字节上限。页面含 VIEWSTATE，正常在几百 KB 内；超限按格式异常处理。
    static let byteLimit = 1024 * 1024

    static var pageURL: URL { URL(string: "\(host)\(pagePath)?code=\(neutralCode)")! }

    static let rechargeMinimum = 30
    static let rechargePresets = [30, 50, 100, 200, 300, 500]
    static let rechargeUnitPrice = Decimal(55) / Decimal(100)

    struct RechargeEstimate {
        let yuan: Int
        let estimatedKwh: Decimal
    }

    struct RechargeTarget: Equatable {
        let building: String
        let room: String
        let systemNo: String
    }

    struct Form {
        let viewState: String
        let viewStateGenerator: String
        let eventValidation: String
        let buildings: [String]
    }

    struct Candidate {
        let systemNo: String
        let building: String
        let room: String
    }

    struct Reading {
        let building: String
        let room: String
        let systemNo: String
        let kwh: Decimal

        /// 学校页面原始的电量文本（如 `17.34`、`0.00`），用于界面显示与缓存。
        let kwhText: String

        // The grid-only result can omit the building or echo the caller's room.
        fileprivate var rechargeEvidence: RechargeTarget? = nil
    }

    enum Outcome {
        case success(Reading)

        /// 同一房间号命中多个系统编号，需要用户选一个；不是错误。
        case ambiguous([Candidate])
    }

    static func rechargeEstimate(_ amount: String) -> RechargeEstimate? {
        let input = amount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asciiDigits(input), let yuan = Int(input), yuan >= rechargeMinimum else { return nil }
        var kwh = Decimal(yuan) / rechargeUnitPrice
        var rounded = Decimal()
        NSDecimalRound(&rounded, &kwh, 2, .plain)
        return RechargeEstimate(yuan: yuan, estimatedKwh: rounded)
    }

    static func rechargeTarget(_ outcome: Outcome, requestedBuilding: String, requestedRoom: String) -> RechargeTarget? {
        let building = requestedBuilding.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = requestedRoom.trimmingCharacters(in: .whitespacesAndNewlines)
        switch outcome {
        case .success(let reading):
            guard let target = reading.rechargeEvidence, target.building == building,
                  target.room == room || target.systemNo == room else { return nil }
            return target
        case .ambiguous(let candidates):
            return uniqueRechargeTarget(in: candidates, building: building, room: room)
        }
    }

    private static func uniqueRechargeTarget(in candidates: [Candidate], building: String, room: String) -> RechargeTarget? {
        guard !building.isEmpty, !room.isEmpty else { return nil }
        let exact = candidates.filter { $0.building == building && ($0.room == room || $0.systemNo == room) }
        guard exact.count == 1, let hit = exact.first, !hit.room.isEmpty, asciiDigits(hit.systemNo),
              candidates.filter({ $0.systemNo == hit.systemNo }).count == 1 else { return nil }
        return RechargeTarget(building: hit.building, room: hit.room, systemNo: hit.systemNo)
    }

    private static func asciiDigits(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func parseForm(_ html: String) throws -> Form {
        if html.contains("open.weixin.qq.com"), !html.contains("id=\"form1\"") {
            throw PowerPageError.authRequired
        }
        let viewState = hidden(html, "__VIEWSTATE")
        let generator = hidden(html, "__VIEWSTATEGENERATOR") ?? ""
        let validation = hidden(html, "__EVENTVALIDATION")
        guard let viewState, let validation, html.contains("id=\"form1\"") else {
            throw PowerPageError.formatChanged("学校电费页面结构已变化，暂时无法查询。")
        }
        let buildings = matches(pattern: #"<option\s+value="([^"]+)""#, in: html)
            .compactMap { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if buildings.isEmpty {
            throw PowerPageError.formatChanged("学校电费页面没有返回楼号列表，稍后再试。")
        }
        return Form(viewState: viewState,
                    viewStateGenerator: generator,
                    eventValidation: validation,
                    buildings: buildings)
    }

    /// 解析查询结果。
    ///
    /// ⚠️ 上游真机实测发现的坑：学校按**模糊匹配**选房。输入 `101` 时，页面会
    /// 同时给出候选表（`1101`、`商铺101校园文化`）**和**第一间房的电量。只看
    /// `yongdianGrid` 就会把 `1101` 的电量当成 `101` 的结果显示给用户。
    ///
    /// 所以必须拿“用户输入的房间号”做精确比对：
    ///  - 候选表里只有一条且与输入完全一致 → 这才是用户要的房间；
    ///  - 其余情况一律回到 [Outcome.ambiguous]，让用户自己选，绝不代猜。
    static func parseResult(_ html: String, requestedRoom: String) throws -> Outcome {
        let requested = requestedRoom.trimmingCharacters(in: .whitespacesAndNewlines)
        let grid = try parseGrid(html)
        let candidates = parseCandidates(html)

        if !candidates.isEmpty {
            let exact = candidates.filter { $0.room.trimmingCharacters(in: .whitespacesAndNewlines) == requested }
            let plotted = grid?.reading
            let consistent = plotted == nil
                || plotted!.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || plotted!.room.trimmingCharacters(in: .whitespacesAndNewlines) == requested
            if exact.count == 1, consistent {
                let hit = exact[0]
                guard let plotted else { throw PowerPageError.roomNotFound }
                var reading = Reading(building: hit.building, room: hit.room, systemNo: hit.systemNo,
                                      kwh: plotted.kwh, kwhText: plotted.kwhText)
                if plotted.systemNo.isEmpty || plotted.systemNo == hit.systemNo {
                    let evidence = uniqueRechargeTarget(in: candidates, building: hit.building, room: requested)
                    if evidence?.systemNo == hit.systemNo { reading.rechargeEvidence = evidence }
                }
                return .success(reading)
            }
            // 模糊命中（输入 101、学校给出 1101）必须交给用户确认。
            return .ambiguous(candidates)
        }

        if let grid {
            let reading = grid.reading
            let trimmed = reading.room.trimmingCharacters(in: .whitespacesAndNewlines)
            // 没有候选表却给了别的房间号，说明学校换了另一间：同样不代猜。
            if !trimmed.isEmpty, trimmed != requested {
                return .ambiguous([Candidate(systemNo: reading.systemNo,
                                             building: reading.building,
                                             room: reading.room)])
            }
            return .success(Reading(building: reading.building,
                                    room: reading.room.isEmpty ? requested : reading.room,
                                    systemNo: reading.systemNo,
                                    kwh: reading.kwh,
                                    kwhText: reading.kwhText))
        }

        if html.contains("楼列表为空") {
            throw PowerPageError.formatChanged("学校电费页面没有可用楼号，请稍后再试。")
        }
        throw PowerPageError.roomNotFound
    }

    static func parseCandidates(_ html: String) -> [Candidate] {
        guard let table = table(html, id: "yonghuGridView") else { return [] }
        let rows = matches(pattern: #"<tr[^>]*>(.*?)</tr>"#, in: table, dotMatchesNewlines: true)
        var result: [Candidate] = []
        for row in rows {
            let cells = cells(row)
            guard cells.count >= 3 else { continue }
            if cells.contains(where: { $0.contains("系统编号") }) { continue }
            let systemNo = cells[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let building = cells[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let room = cells[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if systemNo.isEmpty || room.isEmpty { continue }
            result.append(Candidate(systemNo: systemNo, building: building, room: room))
        }
        return result
    }

    static func parseKwh(_ raw: String) throws -> Decimal {
        let digits = try parseKwhText(raw)
        guard let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else {
            throw PowerPageError.formatChanged("剩余电量不是有效数字。")
        }
        return value
    }

    static func parseKwhText(_ raw: String) throws -> String {
        let text = decodeEntities(raw).replacingOccurrences(of: "\u{00a0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = firstMatch(pattern: #"^([0-9]+(?:\.[0-9]+)?)\s*度$"#, in: text),
              let digits = match.first else {
            throw PowerPageError.formatChanged("剩余电量字段格式已变化：\(text)")
        }
        return digits
    }

    static func formBody(_ form: Form, building: String, room: String) -> String {
        [("__VIEWSTATE", form.viewState),
         ("__VIEWSTATEGENERATOR", form.viewStateGenerator),
         ("__EVENTVALIDATION", form.eventValidation),
         ("lou", building),
         ("yonghu", room),
         ("chaxun", "查询")]
            .map { "\(formEncoded($0.0))=\(formEncoded($0.1))" }
            .joined(separator: "&")
    }

    /// 与 Java `URLEncoder.encode(_, UTF-8)` 等价的表单编码：空格编为 `+`，
    /// 其余保留 `A-Z a-z 0-9 - _ . *`，别的字符按 UTF-8 逐字节 `%XX`。
    static func formEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.*")
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return encoded.replacingOccurrences(of: "%20", with: "+")
    }

    // MARK: - 页面片段

    private struct Grid {
        let reading: Reading
    }

    private static func parseGrid(_ html: String) throws -> Grid? {
        guard let table = table(html, id: "yongdianGrid") else { return nil }
        let cells = cells(table)
        guard let labelIndex = cells.firstIndex(where: { $0.contains("当前剩余电量") }),
              labelIndex + 1 < cells.count else {
            throw PowerPageError.formatChanged("学校电费页面已变化，未能读到剩余电量。")
        }
        let raw = cells[labelIndex + 1]
        let hidden = cells.dropFirst(labelIndex + 2).filter { !$0.isEmpty }
        let reading = Reading(building: "",
                              room: hidden.count > 1 ? hidden[1] : "",
                              systemNo: hidden.first ?? "",
                              kwh: try parseKwh(raw),
                              kwhText: try parseKwhText(raw))
        return Grid(reading: reading)
    }

    private static func hidden(_ html: String, _ name: String) -> String? {
        let pattern = #"name=""# + NSRegularExpression.escapedPattern(for: name) + #""[^>]*value="([^"]*)""#
        guard let value = firstMatch(pattern: pattern, in: html, caseInsensitive: true)?.first else { return nil }
        return decodeEntities(value)
    }

    private static func table(_ html: String, id: String) -> String? {
        let pattern = #"<table[^>]*id=""# + NSRegularExpression.escapedPattern(for: id) + #""[^>]*>"#
        guard let range = firstRange(pattern: pattern, in: html, caseInsensitive: true) else { return nil }
        guard let end = html.range(of: "</table>", range: range.upperBound..<html.endIndex) else { return nil }
        return String(html[range.lowerBound..<end.lowerBound])
    }

    /// 只取 `<td>` 单元格；表格里的 `&nbsp;` 归一到空串，方便按位置读隐藏列。
    private static func cells(_ fragment: String) -> [String] {
        matches(pattern: #"<td[^>]*>(.*?)</td>"#, in: fragment, caseInsensitive: true, dotMatchesNewlines: true)
            .map { stripTags($0) }
    }

    private static func stripTags(_ raw: String) -> String {
        decodeEntities(raw.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: [.regularExpression, .caseInsensitive]))
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: [.regularExpression])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    // MARK: - 正则辅助

    private static func regex(_ pattern: String, caseInsensitive: Bool = false, dotMatchesNewlines: Bool = false) -> NSRegularExpression {
        var options: NSRegularExpression.Options = []
        if caseInsensitive { options.insert(.caseInsensitive) }
        if dotMatchesNewlines { options.insert(.dotMatchesLineSeparators) }
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func firstMatch(pattern: String, in text: String, caseInsensitive: Bool = false) -> [String]? {
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex(pattern, caseInsensitive: caseInsensitive).firstMatch(in: text, range: full) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
        }
    }

    private static func firstRange(pattern: String, in text: String, caseInsensitive: Bool = false) -> Range<String.Index>? {
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex(pattern, caseInsensitive: caseInsensitive).firstMatch(in: text, range: full) else { return nil }
        return Range(match.range, in: text)
    }

    private static func matches(pattern: String, in text: String, caseInsensitive: Bool = false, dotMatchesNewlines: Bool = false) -> [String] {
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex(pattern, caseInsensitive: caseInsensitive, dotMatchesNewlines: dotMatchesNewlines)
            .matches(in: text, range: full)
            .compactMap { match in
                guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
                return String(text[range])
            }
    }
}

enum PowerPageError: LocalizedError, Equatable {
    case authRequired
    case formatChanged(String)
    case roomNotFound

    var errorDescription: String? {
        switch self {
        case .authRequired:
            return "学校电费页面要求先完成微信授权，当前无法直接查询。"
        case .formatChanged(let detail):
            return detail
        case .roomNotFound:
            return "没有找到该房间，请核对楼号与房间号。"
        }
    }
}
