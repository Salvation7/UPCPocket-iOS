import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

function embedded(file, name) {
    const source = readFileSync(new URL("../UPCPocket/" + file, import.meta.url), "utf8");
    const match = source.match(new RegExp("let " + name + ' = #"""\\r?\\n([\\s\\S]*?)\\r?\\n\\s*"""#'));
    assert.ok(match, name);
    return match[1];
}

const end = vm.runInNewContext(embedded("NativeShiguang.swift", "endTimeParser") + "\neventEnd");
const boundary = Date.parse("2026-11-13T00:00Z") / 1000;
assert.equal(end("2026/11/13 06:00 至 07:59", ""), boundary - 60);
assert.equal(end("2026-11-13 07:00 至 08:00", ""), boundary);
assert.equal(end("2026年11月12日 23:00 到 2026年11月13日 08:00", ""), boundary);
assert.equal(end("", "2026.11.13 8:00"), boundary);
for (const raw of ["时间待定", "2026-11-12 14:00", "2026-02-30 09:00–12:00",
    "2025-02-29 09:00~12:00", "2026-11-12 22:00 至 01:00", "2026-11-12 22:00 至 25:00"]) {
    assert.equal(end(raw, ""), null);
}

const origin = "https://libspace.upc.edu.cn";
let messages = [];
let requests = 0;
const window = {
    webkit: { messageHandlers: { libraryRecords: { postMessage(m) { messages.push(m); } } } },
    fetch(_input, opts) { requests++; return Promise.resolve(new Response(opts.testBody, { status: opts.testStatus })); },
};
class XHR {
    open() {}
    addEventListener(_name, callback) { this.callback = callback; }
}
vm.runInNewContext(embedded("LibrarySeats.swift", "recordObserver"), {
    window, location: new URL(origin + "/libseat/"), URL, XMLHttpRequest: XHR,
});
const row = { id:1, loc:"A12", date:"2026-11-25", begin:"08:00", end:"10:00", privateField:"fixture" };
async function read(path, result, method = "GET", testStatus = 200) {
    const payload = JSON.stringify(result);
    const outer = await window.fetch(path, {method, testBody:payload, testStatus});
    assert.equal(await outer.text(), payload);
    await new Promise(resolve => setImmediate(resolve));
}
await read("/rest/v2/user/reservations?token=fixture", {status:"success",data:[row],extra:"fixture"});
assert.equal(messages.length, 1);
assert.equal(messages[0].kind, "current");
assert.equal(messages[0].root.data[0].loc, "A12");
assert.ok(!JSON.stringify(messages[0]).includes("fixture"));
const xhr = new XHR();
xhr.open("GET", "/rest/v2/history/2/50");
xhr.status = 200;
xhr.response = JSON.stringify({data:{reservations:[row]}});
xhr.callback();
assert.equal(messages[1].page, 2);
assert.equal(messages[1].root.data.reservations[0].id, 1);
await read("/rest/v2/user", {data:{unrelated:"fixture"}});
await read("https://example.org/rest/v2/user/reservations", {data:[row]});
await read("/rest/v2/user/reservations", {data:[row]}, "POST");
assert.equal(messages.length, 2);
assert.equal(requests, 4);
await read("/rest/v2/room/layoutByDate/2/2026-11-26", {data:{layout:{
    1002:{id:14,name:"A2",enabled:1,local:false,status:"FREE",privateField:"fixture"},
    1003:{id:15,name:"A3",enabled:true,local:true,status:"FREE"},
    1004:{id:16,name:"A4",enabled:true,local:false,status:"AWAY"}
}}});
assert.equal(messages[2].scope, "2026-11-26 · 阅览室 2");
assert.deepEqual([...messages[2].items.map(s => s.free)], [true,false,false]);
assert.equal(messages[2].items[0].row, 1);
assert.equal(messages[2].items[0].col, 2);
assert.ok(!JSON.stringify(messages[2]).includes("fixture"));
await read("/rest/v2/searchSeats/2026-11-26/480/600", {data:{seats:[]}});
assert.equal(messages[3].scope, "2026-11-26 · 08:00–10:00");
assert.equal(messages[3].items.length, 0);
await read("/rest/v2/room/layoutByDate/2/2026-11-26", {code:"20",status:"fail",data:null,message:"fixture"});
assert.equal(messages[4].httpStatus, 200);
assert.equal(messages[4].root.code, "20");
assert.equal(messages[4].root.status, "fail");
assert.equal(messages[4].items, undefined);
assert.ok(!JSON.stringify(messages[4]).includes("fixture"));
await read("/rest/v2/searchSeats/2026-11-26/480/600", {}, "GET", 429);
assert.equal(messages[5].httpStatus, 429);
assert.equal(messages[5].items, undefined);
await read("/rest/v2/room/layoutByDate/2/2026-11-26", {code:0,status:"success",data:{layout:{}}});
assert.equal(messages[6].root.code, 0);
assert.equal(messages[6].items.length, 0);
console.log("Shiguang times and authorized library records, seat maps and time search passed.");

const card = "https://mb-xyk.upc.edu.cn";
const rechargeScript = "(function () {\n" + embedded("SchoolCardView.swift", "rechargeFormScript") + "\n})()";
class RechargeInput {
    constructor(value = "") {
        this.placeholder = "请输入金额";
        this.value = value;
        this.events = [];
    }
    get value() { return this.currentValue; }
    set value(value) { this.currentValue = value; }
    getClientRects() { return [1]; }
    getAttribute() { return null; }
    dispatchEvent(event) { this.events.push(event.type); }
}

let portalClicks = 0;
const chargeLink = {
    textContent: "卡片充值", children: [],
    getClientRects() { return [1]; },
    click() { portalClicks++; },
};
function rechargeStep(route, body, { inputs = [], links = [], automatically = true, openFromPortal = true } = {}) {
    return vm.runInNewContext(rechargeScript, {
        URL, Event, HTMLInputElement: RechargeInput, location: new URL(route), value: "20.00",
        automatically, openFromPortal,
        document: { body: { innerText: body }, querySelectorAll: selector => selector === "input" ? inputs : links },
    });
}
const loginPage = "欢迎登录移动服务平台\n统一身份认证";
const portalHome = "账户余额\n卡片充值";
const chargeForm = "卡片充值\n充值金额\n立即充值";
assert.equal(rechargeStep(card + "/plat/login", ""), "login");
assert.equal(rechargeStep(card + "/plat/?name=login", loginPage), "login");
assert.equal(rechargeStep(card + "/plat/?ticket=fixture", portalHome, { links: [chargeLink] }), "wait");
assert.equal(rechargeStep(card + "/plat/", portalHome, { links: [chargeLink] }), "opened");
assert.equal(rechargeStep(card + "/plat/", portalHome, { links: [chargeLink], openFromPortal: false }), "wait");
assert.equal(rechargeStep(card + "/plat/", "立即充值", { links: [chargeLink] }), "wait");
assert.equal(portalClicks, 1);

const direct = card + "/campus-card/?name=cardRecharge";
const field = new RechargeInput();
assert.equal(rechargeStep(direct, ""), "wait");
assert.equal(rechargeStep(direct, "", { inputs: [field] }), "filled");
assert.equal(field.value, "20.00");
assert.deepEqual(field.events, ["input", "change"]);
assert.equal(rechargeStep(card + "/plat/#/charge", chargeForm, { inputs: [new RechargeInput()] }), "filled");
assert.equal(rechargeStep(card + "/plat/", "确认支付", { inputs: [new RechargeInput()] }), "wait");
assert.equal(rechargeStep("https://example.org/campus-card/?name=cardRecharge", chargeForm, { inputs: [new RechargeInput()] }), "wait");
assert.equal(rechargeStep(direct, chargeForm, { inputs: [new RechargeInput(), new RechargeInput()] }), "wait");

const edited = new RechargeInput("35");
assert.equal(rechargeStep(direct, chargeForm, { inputs: [edited] }), "existing");
assert.equal(edited.value, "35");
assert.equal(rechargeStep(direct, chargeForm, { inputs: [edited], automatically: false }), "filled");
assert.equal(edited.value, "20.00");
console.log("Campus-card SSO detection, recharge navigation and amount prefill passed.");
