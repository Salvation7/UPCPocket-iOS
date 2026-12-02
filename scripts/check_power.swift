import Foundation

@main
enum PowerFixture {
    static func page(viewState: String = "VS-TOKEN",
                     validation: String = "EV-TOKEN",
                     buildings: [String] = ["01号楼(1)", "02号楼(2)"]) -> String {
        var result = "<!DOCTYPE html><html><head><title>用电查询系统</title></head><body>"
        result += "<form method=\"post\" action=\"./Default.aspx\" id=\"form1\">"
        result += "<input type=\"hidden\" name=\"__VIEWSTATE\" id=\"__VIEWSTATE\" value=\"\(viewState)\" />"
        result += "<input type=\"hidden\" name=\"__VIEWSTATEGENERATOR\" id=\"__VIEWSTATEGENERATOR\" value=\"AAAA1111\" />"
        result += "<input type=\"hidden\" name=\"__EVENTVALIDATION\" id=\"__EVENTVALIDATION\" value=\"\(validation)\" />"
        result += "<select name=\"lou\" id=\"lou\">"
        for building in buildings { result += "<option value=\"\(building)\">\(building)</option>" }
        result += "</select>"
        result += "<input name=\"yonghu\" type=\"text\" id=\"yonghu\" /></form></body></html>"
        return result
    }

    static func successPage(_ kwh: String, systemNo: String = "0000000001", room: String = "1101") -> String {
        """
        <form id="form1">
        <table cellspacing="0" rules="all" id="yongdianGrid" width="200">
          <tr class="yincangtd"><td>&nbsp;</td><td>&nbsp;</td><td>&nbsp;</td><td>&nbsp;</td></tr>
          <tr><td width="110"><span>当前剩余电量:</span></td><td>\(kwh)</td>
              <td class="yincangtd">\(systemNo)</td><td class="yincangtd">\(room)</td></tr>
        </table>
        </form>
        """
    }

    static func ambiguousPage(_ rows: [(String, String, String)]) -> String {
        var result = "<form id=\"form1\"><table id=\"yonghuGridView\">"
        result += "<tr><th>系统编号</th><th>楼号</th><th>房间号</th><th>查询</th></tr>"
        for (systemNo, building, room) in rows {
            result += "<tr><td>\(systemNo)</td><td>\(building)</td><td>\(room)</td>"
            result += "<td><input type=\"submit\" name=\"yonghuGridView$ctl02$chaxunxuanze\" value=\"选择\" /></td></tr>"
        }
        result += "</table></form>"
        return result
    }

    static func rejects(_ action: () throws -> Void) {
        do {
            try action()
            fatalError("Expected the synthetic power page to be rejected")
        } catch {}
    }

    static func expects(_ expected: PowerPageError, _ action: () throws -> Void) {
        do {
            try action()
            fatalError("Expected \(expected) to be thrown")
        } catch let error as PowerPageError {
            precondition(error == expected, "Expected \(expected), got \(error)")
        } catch {
            fatalError("Expected \(expected), got \(error)")
        }
    }

    static func decimal(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

    static func main() {
        // 解析表单三个隐藏字段与楼号列表
        let form = try! NativePowerProtocol.parseForm(page())
        precondition(form.viewState == "VS-TOKEN")
        precondition(form.viewStateGenerator == "AAAA1111")
        precondition(form.eventValidation == "EV-TOKEN")
        precondition(form.buildings == ["01号楼(1)", "02号楼(2)"])

        // 页面被引导到微信授权时按需登录处理
        let wechat = "<html><body>正在跳转 open.weixin.qq.com 授权</body></html>"
        expects(.authRequired) { _ = try NativePowerProtocol.parseForm(wechat) }

        // 缺少事件验证字段时报格式变化而不是静默继续
        let broken = page().replacingOccurrences(
            of: "<input type=\"hidden\" name=\"__EVENTVALIDATION\" id=\"__EVENTVALIDATION\" value=\"EV-TOKEN\" />",
            with: "")
        rejects { _ = try NativePowerProtocol.parseForm(broken) }

        // 唯一房间返回剩余电量并带出系统编号
        if case .success(let reading) = try! NativePowerProtocol.parseResult(successPage("17.34度"), requestedRoom: "1101") {
            precondition(reading.kwh == decimal("17.34"))
            precondition(reading.kwhText == "17.34")
            precondition(reading.systemNo == "0000000001")
            precondition(reading.room == "1101")
        } else { fatalError("Expected a unique-room success") }

        // 整数电量与零电量都能解析
        precondition(try! NativePowerProtocol.parseKwh("0度") == decimal("0"))
        precondition(try! NativePowerProtocol.parseKwh("146度") == decimal("146"))
        precondition(try! NativePowerProtocol.parseKwhText("0.00度") == "0.00")
        if case .success(let zero) = try! NativePowerProtocol.parseResult(successPage("0.00度"), requestedRoom: "1101") {
            precondition(zero.kwh == decimal("0.00"))
            precondition(zero.kwhText == "0.00")
        } else { fatalError("Expected a zero-kwh success") }

        // 电量字段被改成金额单位时报错而不是当成度
        rejects { _ = try NativePowerProtocol.parseKwh("17.34元") }

        // 多房间命中返回候选而不是随便取一个
        let multi = try! NativePowerProtocol.parseResult(
            ambiguousPage([("0000000003", "01号楼(1)", "1101"), ("0000000015", "01号楼(1)", "商铺101")]),
            requestedRoom: "101")
        guard case .ambiguous(let candidates) = multi else { fatalError("Expected ambiguous candidates") }
        precondition(candidates.count == 2)
        precondition(candidates[0].systemNo == "0000000003" && candidates[0].room == "1101")
        precondition(candidates[1].room == "商铺101")

        // 模糊命中时即使页面带着别的房间电量也不能当成用户的结果
        let fuzzyHTML = successPage("17.34度", systemNo: "0022250003", room: "1101")
            + ambiguousPage([("0022250003", "01号楼(1)", "1101")]).replacingOccurrences(of: "<form id=\"form1\">", with: "")
        guard case .ambiguous = try! NativePowerProtocol.parseResult(fuzzyHTML, requestedRoom: "101") else {
            fatalError("输入 101 却直接返回 1101 的电量会串号，必须回到候选确认")
        }

        // 候选里恰好有与输入完全一致的房间时才直接返回
        let exactHTML = successPage("17.34度", systemNo: "0022250003", room: "1101")
            + ambiguousPage([("0022250003", "01号楼(1)", "1101")]).replacingOccurrences(of: "<form id=\"form1\">", with: "")
        if case .success(let exact) = try! NativePowerProtocol.parseResult(exactHTML, requestedRoom: "1101") {
            precondition(exact.room == "1101")
            precondition(exact.systemNo == "0022250003")
            precondition(exact.kwh == decimal("17.34"))
        } else { fatalError("Expected the exact candidate to succeed") }

        let estimated = NativePowerProtocol.rechargeEstimate("30")
        precondition(estimated?.yuan == 30 && estimated?.estimatedKwh == decimal("54.55"))
        precondition(NativePowerProtocol.rechargePresets == [30, 50, 100, 200, 300, 500])
        for invalid in ["", "29", "30.00", "-30", "３０", "999999999999999999999999999"] {
            precondition(NativePowerProtocol.rechargeEstimate(invalid) == nil)
        }
        let building = "01号楼(1)"
        let exactMeter = NativePowerProtocol.RechargeTarget(building: building, room: "1101", systemNo: "0022250003")
        let exactResult = try! NativePowerProtocol.parseResult(exactHTML, requestedRoom: "1101")
        precondition(NativePowerProtocol.rechargeTarget(exactResult, requestedBuilding: building, requestedRoom: "1101") == exactMeter)
        precondition(NativePowerProtocol.rechargeTarget(exactResult, requestedBuilding: "02号楼(2)", requestedRoom: "1101") == nil)
        let byMeter = try! NativePowerProtocol.parseResult(exactHTML, requestedRoom: exactMeter.systemNo)
        guard case .success(let meterReading) = byMeter else { fatalError("Selecting an exact meter must return its reading") }
        precondition(meterReading.room == exactMeter.room && meterReading.systemNo == exactMeter.systemNo)
        precondition(NativePowerProtocol.rechargeTarget(byMeter, requestedBuilding: building, requestedRoom: exactMeter.systemNo) == exactMeter)
        let meterOnly = try! NativePowerProtocol.parseResult(
            successPage("17.34度", systemNo: exactMeter.systemNo, room: exactMeter.room),
            requestedRoom: exactMeter.systemNo)
        guard case .success(let meterOnlyReading) = meterOnly else { fatalError("The grid can also confirm the selected meter") }
        precondition(meterOnlyReading.room == exactMeter.room && meterOnlyReading.kwhText == "17.34")
        let mismatchedMeter = try! NativePowerProtocol.parseResult(
            successPage("17.34度", systemNo: "0000000002", room: exactMeter.room)
                + ambiguousPage([(exactMeter.systemNo, building, exactMeter.room)]),
            requestedRoom: exactMeter.systemNo)
        guard case .ambiguous = mismatchedMeter else { fatalError("A different meter must never supply the selected reading") }
        let duplicateRoom = try! NativePowerProtocol.parseResult(
            successPage("17.34度", systemNo: "", room: exactMeter.room)
                + ambiguousPage([(exactMeter.systemNo, building, exactMeter.room), ("0000000002", building, exactMeter.room)]),
            requestedRoom: exactMeter.systemNo)
        guard case .ambiguous = duplicateRoom else { fatalError("A shared room label cannot identify the selected meter") }
        let gridOnly = try! NativePowerProtocol.parseResult(successPage("17.34度", room: ""), requestedRoom: "1101")
        precondition(NativePowerProtocol.rechargeTarget(gridOnly, requestedBuilding: building, requestedRoom: "1101") == nil)
        let collision = try! NativePowerProtocol.parseResult(
            successPage("17.34度", systemNo: exactMeter.systemNo)
                + ambiguousPage([(exactMeter.systemNo, building, "1101"), ("0000000002", building, exactMeter.systemNo)]),
            requestedRoom: exactMeter.systemNo)
        precondition(NativePowerProtocol.rechargeTarget(collision, requestedBuilding: building, requestedRoom: exactMeter.systemNo) == nil)

        // 页面返回了另一个房间且没有候选表时也不代猜
        let other = try! NativePowerProtocol.parseResult(successPage("5.00度", systemNo: "0000000009", room: "2202"),
                                                         requestedRoom: "1101")
        guard case .ambiguous(let otherCandidates) = other else { fatalError("Expected other-room ambiguity") }
        precondition(otherCandidates.count == 1 && otherCandidates[0].room == "2202")

        // 没有房间时给出明确错误而不是空结果
        expects(.roomNotFound) { _ = try NativePowerProtocol.parseResult("<form id=\"form1\"></form>", requestedRoom: "1101") }

        // 查询表单按真实字段名与顺序编码
        let bodyForm = NativePowerProtocol.Form(viewState: "a b", viewStateGenerator: "G", eventValidation: "E", buildings: [])
        let body = NativePowerProtocol.formBody(bodyForm, building: "01号楼(1)", room: " 1101 ")
        precondition(body.hasPrefix("__VIEWSTATE=a+b&__VIEWSTATEGENERATOR=G&__EVENTVALIDATION=E"))
        precondition(body.contains("lou="))
        precondition(body.contains("yonghu=+1101+"))
        precondition(body.hasSuffix("chaxun=%E6%9F%A5%E8%AF%A2"))
        // 充值按钮的字段名绝不能出现在查询请求里
        precondition(!body.contains("chongzhi"))

        // 页面入口必须带 code 占位值，否则 302 回微信 OAuth
        precondition(NativePowerProtocol.pageURL.absoluteString == "http://dfcz.upc.edu.cn/ShiYou/Default.aspx?code=0")
        precondition(NativePowerProtocol.officialPageURL.absoluteString == "http://dfcz.upc.edu.cn/ShiYou/Default.aspx")
        precondition(NativePowerProtocol.host == "http://dfcz.upc.edu.cn")
        precondition(NativePowerProtocol.formEncoded("a b") == "a+b")
        precondition(NativePowerProtocol.formEncoded("查询") == "%E6%9F%A5%E8%AF%A2")

        print("Power fixtures passed (form fields, buildings, unique/fuzzy/multi-room results, kwh units, form encoding and page URL)")
    }
}
