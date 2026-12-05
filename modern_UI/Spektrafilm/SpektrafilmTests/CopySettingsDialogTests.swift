import XCTest

@MainActor
final class CopySettingsDialogTests: XCTestCase {
    override func setUp() {
        super.setUp()
        let key = Session.clipboardGroupsKey
        let previous = UserDefaults.standard.object(forKey: key)
        addTeardownBlock {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    func testRequestAndCancellationPreserveTheClipboardAndRememberedGroups() throws {
        let s = Session()
        s.selection = URL(fileURLWithPath: "/tmp/source.tif")
        s.clipboardGroups = [.camera]
        s.copySettings()
        let previous = s.clipboard
        s.requestCopySettings()
        XCTAssertNotNil(s.copySettingsRequest)
        XCTAssertEqual(s.clipboard, previous)
        s.copySettingsRequest = nil // sheet dismissal, including Escape
        XCTAssertEqual(s.clipboard, previous)
        XCTAssertEqual(s.clipboardGroups, [.camera])
    }

    func testConfirmationCopiesFrozenSourceAndOnlyConfirmedGroups() throws {
        let s = Session()
        s.selection = URL(fileURLWithPath: "/tmp/source.tif")
        s.sidecar.params.printBrightnessStops = 2
        s.clipboardGroups = [.camera]
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.sidecar.params.printBrightnessStops = -1
        s.selection = URL(fileURLWithPath: "/tmp/other.tif")
        s.confirmCopySettings(requestID: request.id, groups: [.camera])
        XCTAssertEqual(s.clipboard?.sourceName, "source.tif")
        XCTAssertEqual(s.clipboard?.settings.params.printBrightnessStops, 2)
        XCTAssertEqual(s.clipboard?.groups, [.camera])
        XCTAssertEqual(s.clipboardGroups, [.camera])
        XCTAssertNil(s.copySettingsRequest)
    }

    func testPartialChoicePersistsAndIsUsedByQuickCopy() throws {
        let s = Session()
        s.selection = URL(fileURLWithPath: "/tmp/source.tif")
        s.clipboardGroups = [.film, .output]
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.confirmCopySettings(requestID: request.id, items: [.grain, .scannerSharpening])
        XCTAssertEqual(s.clipboard?.items, [.grain, .scannerSharpening])
        XCTAssertEqual(s.clipboardGroups, [.film, .output])

        let reopened = Session()
        reopened.selection = s.selection
        reopened.requestCopySettings()
        XCTAssertEqual(reopened.copySettingsRequest?.items, [.grain, .scannerSharpening])
        reopened.copySettingsRequest = nil
        reopened.copySettings()
        XCTAssertEqual(reopened.clipboard?.items, [.grain, .scannerSharpening])
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    func testNestedDamageSelectionsAreIndependentAndRemembered() throws {
        let session = Session()
        session.selection = URL(fileURLWithPath: "/tmp/source.tif")
        session.clipboardGroups = [.output]
        session.requestCopySettings()
        let first = try XCTUnwrap(session.copySettingsRequest)
        let damageItems = Set(ClipboardGroup.filmDamage.selectionItems)
        let scanItems = Set(ClipboardGroup.output.selectionItems)
        XCTAssertTrue(damageItems.isSubset(of: first.offered))
        XCTAssertTrue(first.items.isDisjoint(with: damageItems),
                      "a previously remembered Scan Output group must not select Film Damage")
        XCTAssertEqual(first.items, scanItems.subtracting(damageItems))

        session.confirmCopySettings(requestID: first.id, items: [.scannerSharpening, .damageDust, .damageAdvance])
        let reopened = Session()
        reopened.selection = session.selection
        reopened.requestCopySettings()
        let second = try XCTUnwrap(reopened.copySettingsRequest)
        XCTAssertEqual(second.items, [.scannerSharpening, .damageDust, .damageAdvance])
        XCTAssertFalse(second.items.contains(.damageScratches))
        XCTAssertFalse(second.items.contains(.damageCleanliness))

        // Clearing the Film Damage group must not clear a separate scan item.
        reopened.confirmCopySettings(requestID: second.id,
                                     items: second.items.subtracting(damageItems))
        reopened.copySettings()
        XCTAssertEqual(reopened.clipboard?.items, [.scannerSharpening])
        XCTAssertEqual(reopened.clipboard?.groups, [.output])

        // Selecting the parent applies the entire displayed Scan subtree.
        reopened.requestCopySettings()
        let third = try XCTUnwrap(reopened.copySettingsRequest)
        reopened.confirmCopySettings(requestID: third.id,
                                     items: third.items.union(scanItems.intersection(third.offered)))
        XCTAssertEqual(reopened.clipboard?.items, scanItems)
        XCTAssertEqual(reopened.clipboard?.groups, [.output, .filmDamage], "model ownership stays separate")
        XCTAssertEqual(reopened.clipboard?.displayedGroups, [.output], "the status counts one visible Scan group")
        XCTAssertFalse(scanItems.contains(.dateBack))
    }
#endif

    func testEmptyRememberedSelectionCanReopenDialogAndEmptyConfirmationDoesNothing() throws {
        let s = Session()
        s.selection = URL(fileURLWithPath: "/tmp/source.tif")
        s.clipboardGroups = []
        XCTAssertTrue(s.canRequestCopySettings)
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.confirmCopySettings(requestID: request.id, groups: [])
        XCTAssertNil(s.clipboard)
        XCTAssertNotNil(s.copySettingsRequest)
        s.confirmCopySettings(requestID: request.id, groups: [.film])
        XCTAssertEqual(s.clipboard?.groups, [.film])
    }

    func testBatchExportAndStaleConfirmationCannotReplaceClipboard() throws {
        let s = Session()
        s.selection = URL(fileURLWithPath: "/tmp/source.tif")
        s.clipboardGroups = [.camera]
        s.copySettings()
        let previous = s.clipboard
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.confirmCopySettings(requestID: UUID(), groups: [.film])
        XCTAssertEqual(s.clipboard, previous)
        s.batchExporting = true
        XCTAssertFalse(s.canRequestCopySettings)
        s.confirmCopySettings(requestID: request.id, groups: [.film])
        XCTAssertEqual(s.clipboard, previous)
        s.copySettingsRequest = nil
        s.requestCopySettings()
        XCTAssertNil(s.copySettingsRequest)
        s.batchExporting = false
    }
}
