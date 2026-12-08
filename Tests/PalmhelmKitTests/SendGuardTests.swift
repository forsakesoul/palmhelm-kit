import XCTest
@testable import PalmhelmKit

final class SendGuardTests: XCTestCase {
    private func t(_ status: String?, bg: Int?) -> TargetSummary {
        TargetSummary(projectName: "p", targetId: "p", status: status, backgroundCommands: bg)
    }

    func testDecodesBackgroundCommandsWhenPresentAndNilWhenAbsent() throws {
        let with = try JSONDecoder().decode(TargetSummary.self, from: Data(#"{"projectName":"p","id":"p","status":"idle","backgroundCommands":2}"#.utf8))
        XCTAssertEqual(with.backgroundCommands, 2)
        let without = try JSONDecoder().decode(TargetSummary.self, from: Data(#"{"projectName":"p","id":"p","status":"idle"}"#.utf8))
        XCTAssertNil(without.backgroundCommands)
        let bad = try JSONDecoder().decode(TargetSummary.self, from: Data(#"{"projectName":"p","id":"p","backgroundCommands":"x"}"#.utf8))
        XCTAssertNil(bad.backgroundCommands)
    }

    func testBackgroundRunning() {
        XCTAssertTrue(ThreadIdentity.backgroundRunning(t("idle", bg: 1)))
        XCTAssertFalse(ThreadIdentity.backgroundRunning(t("idle", bg: nil)))
        XCTAssertFalse(ThreadIdentity.backgroundRunning(t("idle", bg: 0)))
    }

    func testStatusLabelOnlyWhenIdleWithBackgroundAndNeverSaysNone() {
        XCTAssertEqual(ThreadIdentity.backgroundStatusLabel(t("idle", bg: 1)), "空闲 · 后台命令运行中")
        XCTAssertEqual(ThreadIdentity.backgroundStatusLabel(t("done", bg: 3)), "空闲 · 后台命令运行中")
        XCTAssertNil(ThreadIdentity.backgroundStatusLabel(t("idle", bg: nil)))
        XCTAssertNil(ThreadIdentity.backgroundStatusLabel(t("working", bg: 1)))
        XCTAssertNil(ThreadIdentity.backgroundStatusLabel(t(nil, bg: 1)))
    }

    func testNeedsBackgroundConfirm() {
        XCTAssertTrue(SendGuard.needsBackgroundConfirm(t("idle", bg: 1)))
        XCTAssertTrue(SendGuard.needsBackgroundConfirm(t("done", bg: 1)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(t("working", bg: 1)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(t(nil, bg: 1)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(t("unknown", bg: 1)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(t("idle", bg: nil)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(t("idle", bg: 0)))
        XCTAssertFalse(SendGuard.needsBackgroundConfirm(nil))
    }

    func testEnglishCopy() {
        KitL10n.$locale.withValue(Locale(identifier: "en")) {
            XCTAssertEqual(ThreadIdentity.backgroundStatusLabel(t("idle", bg: 1)), "Idle · background commands running")
            XCTAssertEqual(SendGuard.backgroundConfirmAction, "Send Anyway")
        }
    }
}
