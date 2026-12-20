import XCTest
@testable import DT2SampleManager

final class LocalizationTests: XCTestCase {
    func testJapaneseLanguageTags() {
        for tag in ["ja", "ja-JP", "ja_JP", "JA-jp", "ja-Latn-JP"] {
            XCTAssertEqual(L10n.language(for: [tag]), .japanese, tag)
        }
    }

    func testOtherLanguagesFallBackToEnglish() {
        for tag in ["en", "en-US", "fr-FR", "de-DE", "zh-Hant", "ko-KR", "javanese", ""] {
            XCTAssertEqual(L10n.language(for: [tag]), .english, tag)
        }
        XCTAssertEqual(L10n.language(for: []), .english)
    }

    func testFirstPreferredLanguageControlsUI() {
        XCTAssertEqual(L10n.language(for: ["ja-JP", "en-US"]), .japanese)
        XCTAssertEqual(L10n.language(for: ["en-US", "ja-JP"]), .english)
    }

    func testBothTranslationsAndInterpolation() {
        let count = 7
        XCTAssertEqual(L10n.text("\(count)件", "\(count) samples", language: .japanese), "7件")
        XCTAssertEqual(L10n.text("\(count)件", "\(count) samples", language: .english), "7 samples")
    }

    func testUnusedLanguageIsNotEvaluated() {
        var calls = 0
        func value(_ text: String) -> String { calls += 1; return text }
        XCTAssertEqual(L10n.text(value("日本語"), value("English"), language: .english), "English")
        XCTAssertEqual(calls, 1)
    }

    func testDeviceIdentifiersAndFilterIDsAreUnchanged() {
        XCTAssertEqual(DeviceModel.dt2.rawValue, "Digitakt II")
        XCTAssertEqual(DeviceModel.og.rawValue, "Digitakt OG")
        XCTAssertEqual(DriveRAMFilter.used.id, "RAM登録済み")
        XCTAssertEqual(DriveRAMSort.slot.id, "RAM番地順")
        XCTAssertEqual(DriveRAMFilter.used.displayName, L10n.text("RAM登録済み", "In RAM"))
        XCTAssertEqual(DriveRAMSort.slot.displayName, L10n.text("RAM番地順", "RAM Slot Order"))
    }
}
