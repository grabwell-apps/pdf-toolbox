import XCTest
import PDFKit
@testable import PDFToolboxCore

final class SecurityTests: XCTestCase {
    let producer = "Test"

    func testPermissionBitsRoundTrip() {
        for printing in PDFPermissions.Printing.allCases {
            for changes in PDFPermissions.Changes.allCases {
                for copying in [true, false] {
                    // Copying always includes copying for accessibility tools.
                    let p = PDFPermissions(printing: printing, changes: changes, copying: copying, accessibility: true)
                    XCTAssertEqual(PDFPermissions(p: p.p), p, "\(printing) \(changes) \(copying)")
                }
            }
        }
        XCTAssertTrue(PDFPermissions(p: -4).isAll)
    }

    func testEveryLevelOpensInPDFKitAndOurReader() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 3))
        for level in PDFSecurity.Level.allCases {
            var s = Protection.Settings(level: level)
            s.permissions = PDFPermissions(printing: .lowResolution, changes: .fillForms, copying: false)
            let out = try Protection.protect(src, name: "a", settings: s, userPassword: "open1", ownerPassword: "boss1", producer: producer)

            let doc = try XCTUnwrap(PDFDocument(data: out), "\(level)")
            XCTAssertTrue(doc.isLocked, "\(level)")
            XCTAssertFalse(doc.unlock(withPassword: "nope"))
            XCTAssertTrue(doc.unlock(withPassword: "open1"), "\(level)")
            XCTAssertEqual(doc.pageCount, 3)
            XCTAssertTrue(doc.page(at: 0)?.string?.contains("Page 1") ?? false, "\(level)")
            XCTAssertFalse(doc.allowsCopying, "\(level)")

            let f = try PDFFile(data: out)
            XCTAssertTrue(f.needsPassword)
            XCTAssertTrue(f.authenticate(password: "open1"))
            XCTAssertFalse(f.security!.isOwner)
            XCTAssertEqual(f.security!.level, level)
            XCTAssertEqual(f.security!.permissions, s.permissions, "\(level)")
            XCTAssertTrue(String(decoding: try f.pageContent(1), as: UTF8.self).contains("(Page 2)"))
            XCTAssertEqual(f.outline.count, 3, "bookmarks survive")
            let g = try PDFFile(data: out)
            XCTAssertTrue(g.authenticate(password: "boss1"))
            XCTAssertTrue(g.security!.isOwner)
            XCTAssertEqual(Protection.status(of: g).access, .owner)
            XCTAssertTrue(Protection.status(of: g).hasOpenPassword)
        }
    }

    func testRestrictionsWithoutOwnerPasswordGetARandomOne() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var s = Protection.Settings()
        s.permissions.printing = .none
        let out = try Protection.protect(src, name: "a", settings: s, userPassword: "", ownerPassword: nil, producer: producer)
        let f = try PDFFile(data: out)
        XCTAssertFalse(f.needsPassword, "opens without a password")
        XCTAssertFalse(f.security!.isOwner)
        XCTAssertFalse(f.security!.canPrint)
        XCTAssertFalse(f.security!.ownerPasswordIsEmpty())
        XCTAssertFalse(PDFDocument(data: out)!.allowsPrinting)
        // And it can't be removed without that password.
        XCTAssertThrowsError(try Protection.remove(f, name: "a", producer: producer))
    }

    func testRemoveAndChangeNeedTheOwnerPassword() throws {
        let enc = try Protection.protect(try PDFFile(data: PDFCoreTests.sample(pages: 2)), name: "a",
                                         settings: Protection.Settings(level: .aes128), userPassword: "u", ownerPassword: "o", producer: producer)
        let asUser = try PDFFile(data: enc)
        XCTAssertThrowsError(try Protection.remove(asUser, name: "a", producer: producer), "locked")
        XCTAssertTrue(asUser.authenticate(password: "u"))
        XCTAssertThrowsError(try Protection.remove(asUser, name: "a", producer: producer), "user password is not enough")

        let asOwner = try PDFFile(data: enc)
        XCTAssertTrue(asOwner.authenticate(password: "o"))
        let plain = try PDFFile(data: try Protection.remove(asOwner, name: "a", producer: producer))
        XCTAssertNil(plain.security)
        XCTAssertEqual(plain.pageCount, 2)

        // Change only the permissions, keeping the open password (it must be given to keep it).
        var s = Protection.Settings(level: .aes256)
        s.permissions.copying = false
        XCTAssertThrowsError(try Protection.change(asOwner, name: "a", userPassword: nil, currentUserPassword: nil, ownerPassword: "o2",
                                                   settings: s, producer: producer))
        let changed = try Protection.change(asOwner, name: "a", userPassword: nil, currentUserPassword: "u", ownerPassword: "o2",
                                            settings: s, producer: producer)
        let c = try PDFFile(data: changed)
        XCTAssertTrue(c.authenticate(password: "u"))
        XCTAssertFalse(c.security!.canCopy)
        XCTAssertTrue(try PDFFile(data: changed).authenticate(password: "o2"))
        XCTAssertFalse(try PDFFile(data: changed).authenticate(password: "o"))
    }

    func testPasswordRules() {
        XCTAssertNoThrow(try PDFSecurity.check("ünïcode", level: .aes128), "Latin-1 is fine")
        XCTAssertThrowsError(try PDFSecurity.check("日本語", level: .aes128))
        XCTAssertNoThrow(try PDFSecurity.check("日本語", level: .aes256))
        XCTAssertThrowsError(try PDFSecurity.check(String(repeating: "x", count: 33), level: .rc4_128))
    }

    func testScopes() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        let out = try Protection.protect(src, name: "a", settings: Protection.Settings(level: .aes256, scope: .allButMetadata),
                                         userPassword: "u", ownerPassword: "o", producer: producer)
        let f = try PDFFile(data: out)
        XCTAssertEqual(f.security!.scope, .allButMetadata)
        XCTAssertTrue(f.authenticate(password: "u"))
        XCTAssertEqual(f.pageCount, 1)
        XCTAssertTrue(PDFDocument(data: out)!.unlock(withPassword: "u"))
    }

    func testIncrementalUpdateKeepsTheOriginalBytes() throws {
        for data in [PDFCoreTests.sample(pages: 2), PDFDocument(data: PDFCoreTests.sample(pages: 2))!.dataRepresentation()!] {
            let f = try PDFFile(data: data)
            let u = try PDFIncrementalUpdate(file: f)
            var info = f.info ?? PDFDict()
            info["Title"] = .text("New title")
            if let r = f.trailer["Info"]?.refValue { u.replace(r, with: .dict(info)) }
            else { u.trailerChanges["Info"] = .ref(u.add(.dict(info))) }
            let out = u.data()
            XCTAssertEqual(out.prefix(data.count), data.prefix(data.count))
            let g = try PDFFile(data: out)
            XCTAssertFalse(g.wasRepaired)
            XCTAssertEqual(g.info?["Title"]?.textValue, "New title")
            XCTAssertEqual(g.pageCount, 2)
            XCTAssertEqual(PDFDocument(data: out)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "New title")
        }
    }

    func testIncrementalUpdateOfAnEncryptedFile() throws {
        let enc = try Protection.protect(try PDFFile(data: PDFCoreTests.sample(pages: 1)), name: "a",
                                         settings: Protection.Settings(level: .rc4_128), userPassword: "u", ownerPassword: "o", producer: producer)
        let f = try PDFFile(data: enc)
        XCTAssertThrowsError(try PDFIncrementalUpdate(file: f))
        XCTAssertTrue(f.authenticate(password: "o"))
        let u = try PDFIncrementalUpdate(file: f)
        var info = f.info ?? PDFDict()
        info["Author"] = .text("Écrivain")
        u.replace(f.trailer["Info"]!.refValue!, with: .dict(info))
        let out = u.data()
        let g = try PDFFile(data: out)
        XCTAssertTrue(g.authenticate(password: "u"))
        XCTAssertEqual(g.info?["Author"]?.textValue, "Écrivain")
        let doc = PDFDocument(data: out)!
        XCTAssertTrue(doc.unlock(withPassword: "u"))
        XCTAssertEqual(doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Écrivain")
    }
}
