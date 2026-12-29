import Foundation
import Testing
@testable import PalmhelmKit

// #140 第三期：runtime 与 capabilities.send 的宽容解码、只读判断与运行时标签。
// 判断只看 Bridge 声明的字段：send == false 才只读，不按 runtime 推断。
@Suite struct RuntimeCapabilityTests {
    private func decode(_ json: String) throws -> TargetSummary {
        try JSONDecoder().decode(TargetSummary.self, from: Data(json.utf8))
    }

    private static let herdr = #"{"projectName":"h","id":"h","status":"idle","capabilities":{"steer":false,"nativeSteer":false,"queueDeadline":true}}"#
    private static let ph = #"{"projectName":"ph","id":"ph","status":"idle","runtime":"palmhelm-run","capabilities":{"steer":false,"nativeSteer":true,"nativeSendNow":true,"queueDeadline":true}}"#
    private static let plain = #"{"projectName":"p","id":"p","status":"idle","runtime":"plain","capabilities":{"steer":false,"nativeSteer":false,"queueDeadline":true,"send":false}}"#
    private static let rex = #"{"projectName":"r","id":"r","status":"idle","runtime":"rex","capabilities":{"steer":false,"nativeSteer":false,"queueDeadline":true}}"#
    private static let legacy = #"{"projectName":"old","id":"old","status":"idle"}"#

    @Test func decodesFourFrameShapes() throws {
        let h = try decode(Self.herdr), p = try decode(Self.ph), pl = try decode(Self.plain), old = try decode(Self.legacy)
        #expect(h.runtime == nil && h.capabilities?.send == nil)
        #expect(p.runtime == "palmhelm-run" && p.capabilities?.send == nil && p.capabilities?.nativeSendNow == true)
        #expect(pl.runtime == "plain" && pl.capabilities?.send == false)
        #expect(old.runtime == nil && old.capabilities == nil)
    }

    @Test func truthTable() throws {
        let rows: [(String, Bool, Bool, String?)] = [ // json, isHerdrTarget, targetReadOnly, runtimeLabel
            (Self.herdr, true, false, nil),
            (Self.ph, false, false, "palmhelm run"),
            (Self.plain, false, true, "普通终端"),
            (Self.rex, false, false, "Rex"),
            (Self.legacy, true, false, nil),
        ]
        for (json, herdr, readOnly, label) in rows {
            let t = try decode(json)
            #expect(t.isHerdrTarget == herdr, "\(json)")
            #expect(SendGuard.targetReadOnly(t) == readOnly, "\(json)")
            #expect(ThreadIdentity.runtimeLabel(t) == label, "\(json)")
        }
        #expect(SendGuard.targetReadOnly(nil) == false)
    }

    @Test func unknownRuntimeHasNoLabelAndIsNotHerdr() throws {
        let t = try decode(#"{"projectName":"x","id":"x","runtime":"foo","capabilities":{"steer":false}}"#)
        #expect(t.runtime == "foo" && ThreadIdentity.runtimeLabel(t) == nil && !t.isHerdrTarget)
        #expect(!SendGuard.targetReadOnly(t)) // 不按 runtime 推断只读
    }

    // 只看 capabilities.send，runtime 与 send 不一致时以 send 为准（两个方向都测）。
    @Test func readOnlyFollowsSendNotRuntime() throws {
        let plainWithoutSend = try decode(#"{"projectName":"x","id":"x","runtime":"plain","capabilities":{"steer":false}}"#)
        #expect(!SendGuard.targetReadOnly(plainWithoutSend))
        let phButSendFalse = try decode(#"{"projectName":"x","id":"x","runtime":"palmhelm-run","capabilities":{"steer":false,"send":false}}"#)
        #expect(SendGuard.targetReadOnly(phButSendFalse))
        let sendTrue = try decode(#"{"projectName":"x","id":"x","runtime":"plain","capabilities":{"steer":false,"send":true}}"#)
        #expect(!SendGuard.targetReadOnly(sendTrue))
    }

    @Test func wrongShapedOptionalFieldsDoNotFailTheTarget() throws {
        for sendJSON in [#""send":"false""#, #""send":0"#, #""send":{"a":1}"#, #""send":[true]"#] {
            let t = try decode(#"{"projectName":"x","id":"x","capabilities":{"steer":false,\#(sendJSON)}}"#)
            #expect(t.capabilities != nil && t.capabilities?.send == nil, "\(sendJSON)")
            #expect(!SendGuard.targetReadOnly(t))
        }
        for rt in ["7", #"{"a":1}"#, "[1]", "true"] {
            let t = try decode(#"{"projectName":"x","id":"x","runtime":\#(rt)}"#)
            #expect(t.runtime == nil && t.isHerdrTarget, "\(rt)")
        }
    }

    @Test func otherCapabilityFieldsStayStrict() {
        // steer 必填、类型错误照旧整条失败；queueDeadline / nativeSteer / nativeSendNow 类型错误照旧失败。
        for bad in [#"{"projectName":"x","capabilities":{}}"#, #"{"projectName":"x","capabilities":{"steer":"no"}}"#,
                    #"{"projectName":"x","capabilities":{"steer":false,"queueDeadline":"y"}}"#,
                    #"{"projectName":"x","capabilities":{"steer":false,"nativeSteer":1}}"#,
                    #"{"projectName":"x","capabilities":{"steer":false,"nativeSendNow":"y"}}"#] {
            #expect(throws: DecodingError.self, "\(bad)") { try self.decode(bad) }
        }
    }

    @Test func encodeKeepsShapeAndRoundTrips() throws {
        let c = TargetCapabilities(steer: false, queueDeadline: true, nativeSteer: false, send: false)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(TargetCapabilities.self, from: data) == c)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(obj.keys) == ["steer", "queueDeadline", "nativeSteer", "send"])
    }

    @Test func plainNoteIsTheFixedSentence() {
        #expect(SendGuard.plainTargetNote == "这个会话在普通终端里运行，只能查看和审批。用 palmhelm run 启动的会话可以从这里发送。")
        let en = KitL10n.$locale.withValue(Locale(identifier: "en")) { (SendGuard.plainTargetNote, ThreadIdentity.runtimeLabel(try! decode(Self.plain)), ThreadIdentity.runtimeLabel(try! decode(Self.ph))) }
        #expect(en.0 == "This session runs in a plain terminal, so you can only view it and handle approvals. Start it with palmhelm run to send messages from here.")
        #expect(en.1 == "Plain terminal" && en.2 == "palmhelm run")
        let rexEn = KitL10n.$locale.withValue(Locale(identifier: "en")) { ThreadIdentity.runtimeLabel(try! decode(Self.rex)) }
        #expect(rexEn == "Rex")
    }
}
