// Tests for MD5.swift (Last.fm's signature needs MD5, which Foundation lacks on Linux): the RFC 1321 test suite.
import XCTest
@testable import MP3Core

final class MD5Tests: XCTestCase {

    func testRfc1321Vectors() {
        XCTAssertEqual("d41d8cd98f00b204e9800998ecf8427e", MD5.hex(""))
        XCTAssertEqual("0cc175b9c0f1b6a831c399e269772661", MD5.hex("a"))
        XCTAssertEqual("900150983cd24fb0d6963f7d28e17f72", MD5.hex("abc"))
        XCTAssertEqual("f96b697d7cb7938d525a2f31aaf161d0", MD5.hex("message digest"))
        XCTAssertEqual("c3fcd3d76192e4007dfb496cca67e13b", MD5.hex("abcdefghijklmnopqrstuvwxyz"))
        XCTAssertEqual("d174ab98d277d9f5a5611c2c9f419d9f",
                       MD5.hex("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"))
        XCTAssertEqual("57edf4a22be3c955ac49da2e2107b67a",
                       MD5.hex("12345678901234567890123456789012345678901234567890123456789012345678901234567890"))
    }

    func testPaddingEdgesAndUtf8() {
        // 55, 56 and 64 bytes: the length field just fits, needs a second block, fills a block exactly
        XCTAssertEqual("ef1772b6dff9a122358552954ad0df65", MD5.hex(String(repeating: "a", count: 55)))
        XCTAssertEqual("3b0c8ac703f828b04c6c197006d17218", MD5.hex(String(repeating: "a", count: 56)))
        XCTAssertEqual("014842d480b571495a4a0363793f7367", MD5.hex(String(repeating: "a", count: 64)))
        XCTAssertEqual("9e107d9d372bb6826bd81d3542a419d6", MD5.hex("The quick brown fox jumps over the lazy dog"))
        XCTAssertEqual("8e1843033a0f6ee52e2f618aa8ebbef4", MD5.hex("pässword"), "UTF-8 bytes")
    }
}
