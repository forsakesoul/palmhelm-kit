import Testing
import Foundation
@testable import PalmhelmKit

// #253 K1：四种提交（审批、作答、打回、交回终端）的送达待确认状态机，归约表逐行覆盖。
@Suite struct ApprovalSubmissionTests {
    private let me = "dev-me"
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private var key: SubmissionKey { SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap1") }
    private let choices: [SubmissionChoice] = [.allowOnce, .deny(reason: "no"), .answer([.options(question: 0, indexes: [1])]), .revise(reason: "again"), .release]

    private func view(_ status: String, by: String? = nil, expiresT: Int = 9_000_000) -> ApprovalView {
        ApprovalView(id: "ap1", status: status, targetLabel: "d", toolName: "Bash", summary: "ls", createdT: 1, expiresT: expiresT, decidedBy: by)
    }
    private func started(_ c: SubmissionChoice, _ k: SubmissionKey? = nil) -> ApprovalSubmissions {
        var s = ApprovalSubmissions()
        let r = s.submit(k ?? key, choice: c, view: view("pending"))
        #expect(r == .started)
        return s
    }
    private func unconfirmed(_ c: SubmissionChoice) -> ApprovalSubmissions { var s = started(c); s.transport(key); return s }
    private func reconciling(_ c: SubmissionChoice, via event: (inout ApprovalSubmissions) -> Void) -> ApprovalSubmissions { var s = started(c); event(&s); return s }
    private func phase(_ s: ApprovalSubmissions) -> SubmissionPhase? { s.record(key)?.phase }

    // MARK: 请求结果

    @Test func okSettlesMineForEveryKindAndKeepsTheResponse() {
        for c in choices {
            var s = started(c)
            let resp = DecisionResponse(status: c.kind == .release ? "withdrawn" : (c == .allowOnce || c.kind == .answer ? "allowed" : "denied"), reviseCount: nil, hint: "h", message: "m", messageProjected: false)
            s.ok(key, resp, now: t0)
            #expect(phase(s) == .settled(.mine(status: ApprovalStatus(rawValue: resp.status)!, response: resp)), "\(c)")
        }
    }

    @Test func definitiveDeletesTheRecordSoExistingFailureHandlingApplies() {
        var s = started(.allowOnce)
        s.definitive(key)
        #expect(s.record(key) == nil && s.held(scope: "bridge-A", now: t0).isEmpty)
    }

    @Test func transportKeepsTheChoiceAsUnconfirmed() {
        for c in choices {
            let s = unconfirmed(c)
            #expect(phase(s) == .unconfirmed)
            #expect(s.record(key)?.choice == c, "选择只读保留")
        }
    }

    @Test func conflictGoesToReconcilingWithoutParsingTheBody() {
        var s = started(.release)
        s.conflict(key)
        #expect(phase(s) == .reconciling)
    }

    // MARK: 单飞

    @Test func secondSubmitIsBusyInEveryOpenPhaseAndNeverSendsAgain() {
        var retryable = unconfirmed(.allowOnce); retryable.beginReconcile(key); retryable.reconciled(key, view: view("pending"), now: t0)
        var open: [(String, ApprovalSubmissions)] = [
            ("submitting", started(.allowOnce)),
            ("unconfirmed", unconfirmed(.allowOnce)),
            ("reconciling", reconciling(.allowOnce) { $0.conflict(key) }),
            ("retryable", retryable),
        ]
        for i in open.indices {
            let before = open[i].1.record(key)
            let r = open[i].1.submit(key, choice: .deny(reason: nil), view: view("pending"))
            #expect(r == .busy, "\(open[i].0)")
            #expect(open[i].1.record(key) == before, "busy 不改记录，也不发请求")
        }
    }

    @Test func settledRecordDoesNotBlockANewSubmitAndOtherKeysAreIndependent() {
        var s = started(.allowOnce)
        s.ok(key, DecisionResponse(status: "allowed"), now: t0)
        let r1 = s.submit(key, choice: .allowOnce, view: view("pending"))
        #expect(r1 == .started)
        let other = SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap2")
        let r2 = s.submit(other, choice: .release, view: view("pending")); #expect(r2 == .started)
    }

    // MARK: 核对（来自传输失败）

    @Test func reconciledMineForEveryKindWhenDecidedByMe() {
        let cases: [(SubmissionChoice, String)] = [(.allowOnce, "allowed"), (.deny(reason: nil), "denied"), (.answer([]), "allowed"), (.revise(reason: nil), "denied"), (.release, "withdrawn")]
        for (c, status) in cases {
            var s = unconfirmed(c)
            let began = s.beginReconcile(key)
            #expect(began)
            s.reconciled(key, view: view(status, by: me), now: t0)
            #expect(phase(s) == .settled(.mine(status: ApprovalStatus(rawValue: status)!, response: nil)), "\(c)")
        }
    }

    @Test func otherDecisionByMeOrByAnotherDeviceIsElsewhere() {
        var a = unconfirmed(.allowOnce); a.beginReconcile(key)
        a.reconciled(key, view: view("denied", by: me), now: t0)           // 本机做了另一种决定
        #expect(phase(a) == .settled(.elsewhere))
        for status in ["allowed", "denied", "withdrawn"] {
            var s = unconfirmed(status == "withdrawn" ? .release : .allowOnce); s.beginReconcile(key)
            s.reconciled(key, view: view(status, by: "dev-other"), now: t0)
            #expect(phase(s) == .settled(.elsewhere), "\(status)")
        }
    }

    @Test func withdrawnDependsOnDecidedBy() {
        var hook = unconfirmed(.release); hook.beginReconcile(key)
        hook.reconciled(key, view: view("withdrawn", by: nil), now: t0)
        #expect(phase(hook) == .settled(.withdrawnByAgent), "钩子侧撤回不写 decided_by")
        var hook2 = unconfirmed(.allowOnce); hook2.beginReconcile(key)
        hook2.reconciled(key, view: view("withdrawn", by: ""), now: t0)
        #expect(phase(hook2) == .settled(.withdrawnByAgent))
        var mine = unconfirmed(.release); mine.beginReconcile(key)
        mine.reconciled(key, view: view("withdrawn", by: me), now: t0)
        #expect(phase(mine) == .settled(.mine(status: .withdrawn, response: nil)))
    }

    @Test func expiredStatusAndPendingPastDeadlineAreExpiredWithoutRetry() {
        var a = unconfirmed(.allowOnce); a.beginReconcile(key)
        a.reconciled(key, view: view("expired"), now: t0)
        #expect(phase(a) == .settled(.expired))
        var b = unconfirmed(.allowOnce); b.beginReconcile(key)
        b.reconciled(key, view: view("pending", expiresT: 1_000_000), now: Date(timeIntervalSince1970: 1_000)) // expiresT 为毫秒，到点即过期
        #expect(phase(b) == .settled(.expired))
        let again = b.retry(key)
        #expect(!again)
    }

    @Test func pendingAfterConnectivityLossIsRetryableAndRetryReconcilesBeforeResending() {
        var s = unconfirmed(.deny(reason: "no")); s.beginReconcile(key)
        let first = s.reconciled(key, view: view("pending"), now: t0)
        #expect(first == .none)
        #expect(phase(s) == .retryable)
        let began = s.retry(key)
        #expect(began)
        #expect(phase(s) == .reconciling, "重试先核对，不直接发送")
        let second = s.reconciled(key, view: view("pending"), now: t0)
        #expect(second == .resubmit(.deny(reason: "no")))
        #expect(phase(s) == .submitting)
        s.ok(key, DecisionResponse(status: "denied"), now: t0)
        #expect(phase(s) == .settled(.mine(status: .denied, response: DecisionResponse(status: "denied"))))
    }

    @Test func retryFindingTheDecisionAlreadyTookEffectDoesNotResend() {
        var s = unconfirmed(.revise(reason: "again"))
        let began = s.retry(key)
        #expect(began)
        let action = s.reconciled(key, view: view("denied", by: me), now: t0)
        #expect(action == .none, "已生效：不再发送")
        #expect(phase(s) == .settled(.mine(status: .denied, response: nil)))
    }

    @Test func retryNotOfferedOutsideUnconfirmedOrRetryable() {
        var sub = started(.allowOnce); let r1 = sub.retry(key); #expect(!r1)
        var rec = reconciling(.allowOnce) { $0.conflict(key) }; let r2 = rec.retry(key); #expect(!r2)
        rec.reconciled(key, view: view("pending"), now: t0)
        #expect(phase(rec) == .settled(.refused(.conflict))); let r3 = rec.retry(key); #expect(!r3)
        var done = started(.allowOnce); done.ok(key, DecisionResponse(status: "allowed"), now: t0); let r4 = done.retry(key); #expect(!r4)
    }

    // MARK: 409 / 失败路径

    @Test func conflictThenPendingIsRefusedNotRetryable() {
        var s = reconciling(.allowOnce) { $0.conflict(key) }
        s.reconciled(key, view: view("pending"), now: t0)
        #expect(phase(s) == .settled(.refused(.conflict)))
    }

    @Test func conflictRefusalIsHeldTenSecondsThenPrunedAndNotOpen() {
        var s = reconciling(.allowOnce) { $0.conflict(key) }
        s.reconciled(key, view: view("pending"), now: t0)
        #expect(!s.hasOpenRecord(scope: "bridge-A", approvalId: "ap1"))
        #expect(s.held(scope: "bridge-A", now: t0.addingTimeInterval(9)).count == 1)
        s.prune(now: t0.addingTimeInterval(11))
        #expect(s.held(scope: "bridge-A", now: t0.addingTimeInterval(11)).isEmpty && s.record(key) == nil)
        let again = s.submit(key, choice: .allowOnce, view: view("pending")); #expect(again == .started)
    }

    @Test func postUnauthorizedWhileSubmittingIsRefusedAuth() {
        var s = started(.allowOnce); s.unauthorized(key, now: t0)
        #expect(phase(s) == .settled(.refused(.auth)))
    }

    @Test func authLostRefusesEveryOpenPhaseOfTheScopeOnly() {
        let k2 = SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap2")
        let k3 = SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap3")
        let k4 = SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap4")
        let k5 = SubmissionKey(scope: "bridge-A", deviceId: me, approvalId: "ap5")
        let other = SubmissionKey(scope: "bridge-B", deviceId: me, approvalId: "ap1")
        var s = ApprovalSubmissions()
        for k in [key, k2, k3, k4, k5, other] { _ = s.submit(k, choice: .allowOnce, view: view("pending")) }
        s.transport(k2)
        s.transport(k3); s.beginReconcile(k3)
        s.transport(k4); s.beginReconcile(k4); s.reconciled(k4, view: view("pending"), now: t0) // retryable
        s.ok(k5, DecisionResponse(status: "allowed"), now: t0)
        s.authLost(scope: "bridge-A", now: t0)
        for k in [key, k2, k3, k4] { #expect(s.record(k)?.phase == .settled(.refused(.auth))) }
        #expect(s.record(k5)?.phase == .settled(.mine(status: .allowed, response: DecisionResponse(status: "allowed"))), "已 settled 不动")
        #expect(s.record(other)?.phase == .submitting, "其他 scope 不动")
        // 迟到事件是空操作
        s.ok(key, DecisionResponse(status: "allowed"), now: t0); s.transport(key); s.definitive(key); s.conflict(key)
        s.reconciled(k3, view: view("allowed", by: me), now: t0); s.notFound(k3, now: t0)
        #expect(s.record(key)?.phase == .settled(.refused(.auth)) && s.record(k3)?.phase == .settled(.refused(.auth)))
    }

    @Test func conflictThenDecidedElsewhereOrMineOrExpired() {
        var e = reconciling(.allowOnce) { $0.conflict(key) }; e.reconciled(key, view: view("denied", by: "dev-other"), now: t0)
        #expect(phase(e) == .settled(.elsewhere))
        var m = reconciling(.answer([])) { $0.conflict(key) }; m.reconciled(key, view: view("allowed", by: me), now: t0)
        #expect(phase(m) == .settled(.mine(status: .allowed, response: nil)))
        var x = reconciling(.release) { $0.conflict(key) }; x.reconciled(key, view: view("expired"), now: t0)
        #expect(phase(x) == .settled(.expired))
    }

    @Test func reconcileFailedGoesBackToUnconfirmedAndNotFoundIsUnverifiable() {
        var s = unconfirmed(.allowOnce); s.beginReconcile(key)
        s.reconcileFailed(key)
        #expect(phase(s) == .unconfirmed)
        s.beginReconcile(key); s.notFound(key, now: t0)
        #expect(phase(s) == .settled(.unverifiable))
    }

    @Test func unauthorizedIsRefusedAuthFromReconcileOrResubmit() {
        var a = unconfirmed(.allowOnce); a.beginReconcile(key); a.unauthorized(key)
        #expect(phase(a) == .settled(.refused(.auth)))
        var b = unconfirmed(.allowOnce); b.retry(key)
        let action = b.reconciled(key, view: view("pending"), now: t0)
        #expect(action == .resubmit(.allowOnce))
        b.unauthorized(key)  // 重投返回 401/403
        #expect(phase(b) == .settled(.refused(.auth)))
        let again = b.retry(key)
        #expect(!again)
    }

    // MARK: 幂等与乱序

    @Test func duplicateAndOutOfOrderEventsAreNoOps() {
        var s = started(.allowOnce)
        s.ok(key, DecisionResponse(status: "allowed"), now: t0)
        let settled = s
        s.ok(key, DecisionResponse(status: "denied"), now: t0)
        s.transport(key); s.conflict(key); s.definitive(key)
        s.reconciled(key, view: view("denied", by: "dev-other"), now: t0)
        s.reconcileFailed(key); s.notFound(key, now: t0); s.unauthorized(key); s.beginReconcile(key)
        #expect(s == settled, "终态之后的重复或迟到事件不改变结果")

        var u = unconfirmed(.allowOnce)
        u.transport(key); u.conflict(key)
        #expect(phase(u) == .unconfirmed, "只有 submitting 才接 transport / conflict")
        let b1 = u.beginReconcile(key)
        let b2 = u.beginReconcile(key)
        #expect(b1 && !b2, "重复开始核对不重复发 detail")
        u.reconciled(key, view: view("allowed", by: me), now: t0)
        let after = u
        u.reconciled(key, view: view("denied", by: "dev-other"), now: t0)
        #expect(u == after)
    }

    @Test func lateOkAfterTransportStillSettlesMine() {
        var s = unconfirmed(.allowOnce)
        s.ok(key, DecisionResponse(status: "allowed"), now: t0)
        #expect(phase(s) == .settled(.mine(status: .allowed, response: DecisionResponse(status: "allowed"))))
    }

    // MARK: 投影与 scope

    @Test func heldKeepsOpenRecordsAndSettledOnesForTenSeconds() {
        var s = started(.allowOnce)
        #expect(s.held(scope: "bridge-A", now: t0).count == 1)
        s.ok(key, DecisionResponse(status: "allowed"), now: t0)
        #expect(s.held(scope: "bridge-A", now: t0.addingTimeInterval(9.9)).count == 1)
        #expect(s.held(scope: "bridge-A", now: t0.addingTimeInterval(10)).isEmpty)
        s.prune(now: t0.addingTimeInterval(10))
        #expect(s.record(key) == nil)
    }

    @Test func recordsDoNotCrossScopesAndRemoveClearsOnlyThatScope() {
        let b = SubmissionKey(scope: "bridge-B", deviceId: "dev-b", approvalId: "ap1")
        var s = started(.allowOnce)
        let rb = s.submit(b, choice: .release, view: view("pending"))
        #expect(rb == .started, "同一 approvalId 在另一 scope 互不影响")
        #expect(s.held(scope: "bridge-A", now: t0).map(\.key) == [key])
        #expect(s.held(scope: "bridge-B", now: t0).map(\.key) == [b])
        s.remove(scope: "bridge-A")
        #expect(s.record(key) == nil && s.record(b) != nil)
    }

    @Test func abandonInFlightMarksSubmittingAsUnconfirmedAndUnconfirmedListsForReconnect() {
        var s = started(.allowOnce)
        s.abandonInFlight(scope: "bridge-A")
        #expect(phase(s) == .unconfirmed)
        #expect(s.unconfirmed(scope: "bridge-A") == [key])
        #expect(s.unconfirmed(scope: "bridge-B").isEmpty)
        #expect(s.hasOpenRecord(scope: "bridge-A", approvalId: "ap1"))
        s.beginReconcile(key); s.reconciled(key, view: view("allowed", by: me), now: t0)
        #expect(!s.hasOpenRecord(scope: "bridge-A", approvalId: "ap1"))
    }

    // MARK: 文案

    @Test func displayDisablesButtonsAndOffersRetryOnlyWhereDesigned() {
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            let u = unconfirmed(.deny(reason: "no")).record(key)!.display
            #expect(u.text == "送达待确认 · 已保留你的选择「拒绝」，重连后自动核对，不会自动重发")
            #expect(u.tone == .warn && u.buttonsDisabled && u.canRetry)
            let sub = started(.allowOnce).record(key)!.display
            #expect(sub.text == "提交中…" && sub.tone == .secondary && sub.buttonsDisabled && !sub.canRetry)
            var r = unconfirmed(.allowOnce); r.beginReconcile(key)
            #expect(r.record(key)!.display.text == "正在核对结果…")
            r.reconciled(key, view: view("pending"), now: t0)
            let rd = r.record(key)!.display
            #expect(rd.text == "没有送达 · 你的选择已保留，点「重试」再提交" && rd.tone == .bad && rd.canRetry)
            var c = reconciling(.allowOnce) { $0.conflict(key) }; c.reconciled(key, view: view("pending"), now: t0)
            #expect(c.record(key)!.display.canRetry == false && c.record(key)!.display.tone == .bad)
            var a = unconfirmed(.allowOnce); a.beginReconcile(key); a.unauthorized(key)
            #expect(a.record(key)!.display.text == "这台设备已被撤销或需要重新配对，无法确认这次提交" && !a.record(key)!.display.canRetry)
        }
    }

    @Test func settledNotesDistinguishConfirmedByReconcileFromOriginalWording() {
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            func note(_ c: SubmissionChoice, status: String, by: String?) -> String {
                var s = unconfirmed(c); s.beginReconcile(key); s.reconciled(key, view: view(status, by: by), now: t0)
                return s.record(key)!.display.text
            }
            #expect(note(.allowOnce, status: "allowed", by: me) == "已允许一次")
            #expect(note(.deny(reason: nil), status: "denied", by: me) == "已拒绝（重连后核对确认）")
            #expect(note(.answer([]), status: "allowed", by: me) == "答案已提交（由钩子转达给 agent）")
            #expect(note(.revise(reason: nil), status: "denied", by: me) == "已打回（重连后核对确认）")
            #expect(note(.release, status: "withdrawn", by: me) == "已交回终端")
            #expect(note(.allowOnce, status: "denied", by: "dev-other") == "这一条已在别处处理")
            #expect(note(.release, status: "withdrawn", by: nil) == "agent 已撤回这一条")
            #expect(note(.allowOnce, status: "expired", by: nil) == "已过期，没有提交")
            var ok = started(.deny(reason: nil)); ok.ok(key, DecisionResponse(status: "denied"), now: t0)
            #expect(ok.record(key)!.display.text == "已拒绝", "200 路径不带“核对确认”")
            var nf = unconfirmed(.allowOnce); nf.beginReconcile(key); nf.notFound(key, now: t0)
            #expect(nf.record(key)!.display.text == "结果无法核对（记录已清理），请到终端确认")
        }
    }

    @Test func unauthorizedIsNoOpOutsideSubmittingAndReconciling() {
        var u = unconfirmed(.allowOnce); u.unauthorized(key, now: t0)
        #expect(phase(u) == .unconfirmed)
        var r = unconfirmed(.allowOnce); r.beginReconcile(key); r.reconciled(key, view: view("pending"), now: t0)
        r.unauthorized(key, now: t0)
        #expect(phase(r) == .retryable)
    }

    @Test func definitiveAfterResubmitDeletesTheRecord() {
        var s = unconfirmed(.allowOnce); s.retry(key)
        #expect(s.reconciled(key, view: view("pending"), now: t0) == .resubmit(.allowOnce))
        #expect(phase(s) == .submitting)
        s.definitive(key)
        #expect(s.record(key) == nil)
    }

    @Test func retryableCanBeReconciledAndSettlesWhenHandledElsewhere() {
        var s = unconfirmed(.allowOnce); s.beginReconcile(key); s.reconciled(key, view: view("pending"), now: t0)
        #expect(s.retryable(scope: "bridge-A") == [key] && s.unconfirmed(scope: "bridge-A").isEmpty)
        let began = s.beginReconcile(key); #expect(began)
        #expect(phase(s) == .reconciling)
        #expect(s.reconciled(key, view: view("denied", by: "dev-other"), now: t0) == .none)
        #expect(phase(s) == .settled(.elsewhere))
    }

    @Test func retryableReconcileStillPendingGoesBackWithoutResubmit() {
        var s = unconfirmed(.allowOnce); s.beginReconcile(key); s.reconciled(key, view: view("pending"), now: t0)
        s.beginReconcile(key)
        #expect(s.reconciled(key, view: view("pending"), now: t0) == .none)
        #expect(phase(s) == .retryable)
    }

    /// 穷举本文件的全部文案：每个选择经真实事件到达的每个阶段与结果，en 下都不能漏回中文原文（键缺英文时 KitL10n 回退为键本身）。
    @Test func englishCatalogHasEveryDisplayString() {
        func hasHan(_ t: String) -> Bool { t.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
        let steps: [(String, (inout ApprovalSubmissions, SubmissionChoice) -> Void)] = [
            ("submitting", { _, _ in }),
            ("unconfirmed", { s, _ in s.transport(key) }),
            ("reconciling", { s, _ in s.transport(key); s.beginReconcile(key) }),
            ("retryable", { s, _ in s.transport(key); s.beginReconcile(key); s.reconciled(key, view: view("pending"), now: t0) }),
            ("mine+response", { s, c in s.ok(key, DecisionResponse(status: c.successStatus.rawValue), now: t0) }),
            ("mine+confirmed", { s, c in s.transport(key); s.beginReconcile(key); s.reconciled(key, view: view(c.successStatus.rawValue, by: me), now: t0) }),
            ("elsewhere", { s, _ in s.transport(key); s.beginReconcile(key); s.reconciled(key, view: view("denied", by: "other"), now: t0) }),
            ("expired", { s, _ in s.transport(key); s.beginReconcile(key); s.reconciled(key, view: view("expired"), now: t0) }),
            ("withdrawnByAgent", { s, _ in s.transport(key); s.beginReconcile(key); s.reconciled(key, view: view("withdrawn"), now: t0) }),
            ("unverifiable", { s, _ in s.transport(key); s.beginReconcile(key); s.notFound(key, now: t0) }),
            ("refused.auth", { s, _ in s.unauthorized(key, now: t0) }),
            ("refused.conflict", { s, _ in s.conflict(key); s.reconciled(key, view: view("pending"), now: t0) }),
        ]
        KitL10n.$locale.withValue(Locale(identifier: "en")) {
            for c in choices { for (name, step) in steps {
                var s = started(c); step(&s, c)
                let text = s.record(key)!.display.text
                #expect(!hasHan(text), "\(name) \(c)：\(text)")
            } }
        }
    }
}
