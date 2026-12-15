// MIT License - Copyright (c) fintonlabs.com
import XCTest
@testable import StrataCore

final class ReleaseTests: XCTestCase {
    func testVersionsCompareByNumber() {
        XCTAssertTrue(Release.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(Release.isNewer("1.0.1", than: "1.0"))
        XCTAssertFalse(Release.isNewer("1.0", than: "1.0.0"))
        XCTAssertFalse(Release.isNewer("0.1.0", than: "0.2.0"))
        XCTAssertFalse(Release.isNewer("nightly", than: "0.1.0"))
    }
    func testReadsGitHubAnswer() {
        func json(_ name: String, _ scheme: String = "https") -> Data { Data(#"{"tag_name":"v0.2.0","html_url":"https://x.test/r","body":" Faster. \n","assets":[{"name":"notes.txt","browser_download_url":"https://x.test/n"},{"name":"\#(name)","browser_download_url":"\#(scheme)://x.test/d"}]}"#.utf8) }
        let r = Release(github: json("Strata-0.2.0.dmg"))
        XCTAssertEqual(r?.version, "0.2.0"); XCTAssertEqual(r?.notes, "Faster."); XCTAssertEqual(r?.image.absoluteString, "https://x.test/d")
        XCTAssertNil(Release(github: json("Strata.zip")), "a release with nothing to install is not an update")
        XCTAssertNil(Release(github: json("Strata.dmg", "http")))
        XCTAssertNil(Release(github: Data("{}".utf8)))
    }

    func testReleaseFromThePageAddress() {
        func at(_ u: String) -> Release? { Release(page: URL(string: u)!, repo: "me/app") }
        let r = at("https://github.com/me/app/releases/tag/v0.2.0")
        XCTAssertEqual(r?.version, "0.2.0"); XCTAssertEqual(r?.image.absoluteString, "https://github.com/me/app/releases/download/v0.2.0/Strata-0.2.0.dmg")
        for bad in ["https://github.com/me/app/releases", "https://github.com/you/app/releases/tag/v0.2.0", "https://example.com/me/app/releases/tag/v0.2.0", "http://github.com/me/app/releases/tag/v0.2.0", "https://github.com/me/app/releases/tag/v1/../x", "https://github.com/me/app/releases/tag/v"] { XCTAssertNil(at(bad), bad) }
    }
}
