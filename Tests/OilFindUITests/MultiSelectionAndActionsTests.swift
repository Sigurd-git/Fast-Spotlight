import AppKit
import XCTest
import OilFindCore
@testable import OilFindApp

final class MultiSelectionAndActionsTests: XCTestCase {
    private func makeFixture(count: Int = 8) throws -> (root: URL, store: IndexStore, config: IndexConfig) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OilFindMulti-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<count {
            try Data("file-\(index)".utf8).write(to: root.appendingPathComponent(String(format: "item%02d.txt", index)))
        }
        let config = IndexConfig(rootPath: root.path, indexSystemDirs: true)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 1).run()), config: config)
        store.write { store.buildHash() }
        return (root, store, config)
    }

    private func makeController(store: IndexStore, query: String = "item") throws -> (SearchViewController, SearchPanel, NSTableView) {
        let panel = SearchPanel(snapshot: true)
        let controller = panel.searchController
        try controller.prepareSnapshot(state: "results", query: query, options: .init(sort: .name, ascending: true), store: store, selection: 0)
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(controller.results.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        return (controller, panel, table)
    }

    private func key(_ code: UInt16, characters: String = "", flags: NSEvent.ModifierFlags = [], windowNumber: Int = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: 0, windowNumber: windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    private func mouse(_ type: NSEvent.EventType, table: NSTableView, row: Int, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let rect = table.rect(ofRow: row)
        return NSEvent.mouseEvent(with: type,
                                  location: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil),
                                  modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: table.window?.windowNumber ?? 0, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func savePasteboard() -> [NSPasteboardItem] {
        (NSPasteboard.general.pasteboardItems ?? []).map { source in
            let copy = NSPasteboardItem()
            for type in source.types {
                if let data = source.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    func testSelectionStateMachineTransitionsAndReconcile() {
        var state = ResultSelectionState()
        state.selectSingle(2, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integer: 2))
        XCTAssertEqual(state.focusedRow, 2)
        XCTAssertEqual(state.anchorRow, 2)

        // Shift+Click forward, then farther, then backward across anchor.
        state.extendRange(to: 5, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integersIn: 2...5))
        XCTAssertEqual(state.focusedRow, 5)
        XCTAssertEqual(state.anchorRow, 2)

        state.extendRange(to: 3, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integersIn: 2...3))
        XCTAssertEqual(state.focusedRow, 3)
        XCTAssertEqual(state.anchorRow, 2)

        state.extendRange(to: 0, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integersIn: 0...2))
        XCTAssertEqual(state.focusedRow, 0)
        XCTAssertEqual(state.anchorRow, 2)

        // Cmd+Click toggle adds and removes cleanly.
        state.toggle(6, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet([0, 1, 2, 6]))
        XCTAssertEqual(state.focusedRow, 6)
        XCTAssertEqual(state.anchorRow, 6)

        state.toggle(6, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet([0, 1, 2]))
        XCTAssertEqual(state.focusedRow, 2)

        state.toggle(0, count: 10)
        state.toggle(1, count: 10)
        state.toggle(2, count: 10)
        XCTAssertTrue(state.isEmpty)
        XCTAssertNil(state.focusedRow)
        XCTAssertNil(state.anchorRow)

        // Shift from empty anchors at 0.
        state.extendRange(to: 3, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integersIn: 0...3))
        XCTAssertEqual(state.anchorRow, 0)
        XCTAssertEqual(state.focusedRow, 3)

        // Normal select resets range and updates anchor.
        state.selectSingle(7, count: 10)
        XCTAssertEqual(state.selectedRows, IndexSet(integer: 7))
        XCTAssertEqual(state.anchorRow, 7)

        // Reconcile keeps surviving rows and falls back safely when all disappear.
        state.reconcile(survivingRows: IndexSet([1, 4]), resolvedFocused: 4, resolvedAnchor: nil, fallbackRow: 2, count: 6)
        XCTAssertEqual(state.selectedRows, IndexSet([1, 4]))
        XCTAssertEqual(state.focusedRow, 4)
        XCTAssertEqual(state.anchorRow, 4)

        state.reconcile(survivingRows: IndexSet(), resolvedFocused: nil, resolvedAnchor: nil, fallbackRow: 9, count: 5)
        XCTAssertEqual(state.selectedRows, IndexSet(integer: 4))
        XCTAssertEqual(state.focusedRow, 4)

        state.reconcile(survivingRows: IndexSet(), resolvedFocused: nil, resolvedAnchor: nil, fallbackRow: 0, count: 0)
        XCTAssertTrue(state.isEmpty)
        XCTAssertNil(state.focusedRow)
    }

    func testKeyboardAndPointerMultiSelectionPreservesSearchEditorCmdA() throws {
        let (root, store, _) = try makeFixture(count: 10)
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, window, table) = try makeController(store: store)
        defer { window.close() }

        let oldLanguage = L10n.snapshotChinese
        L10n.snapshotChinese = true
        defer { L10n.snapshotChinese = oldLanguage }

        // Shift+Down extends; Shift+Up shrinks and reverses across anchor.
        XCTAssertTrue(controller.handleKey(key(125)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integer: 1))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integersIn: 1...3))
        XCTAssertEqual(controller.results.selectedRow, 3)
        XCTAssertTrue(controller.footer.text.contains("已选 3 项"))
        XCTAssertEqual(controller.quickLook.selectedURLs?().count, 3)

        let visiblePlates = table.subviews.compactMap { $0 as? TintPlate }.filter { !$0.isHidden && $0.alphaValue > 0 }
        XCTAssertEqual(visiblePlates.count, 3)

        XCTAssertTrue(controller.handleKey(key(126, flags: .shift)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integersIn: 1...2))
        XCTAssertEqual(controller.results.selectedRow, 2)

        XCTAssertTrue(controller.handleKey(key(126, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(126, flags: .shift)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integersIn: 0...1))
        XCTAssertEqual(controller.results.selectedRow, 0)

        // Plain arrow resets multi-selection to single item.
        XCTAssertTrue(controller.handleKey(key(125)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integer: 1))

        // Shift+Click & Cmd+Click via table.mouseDown.
        table.mouseDown(with: mouse(.leftMouseDown, table: table, row: 4, flags: .shift))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integersIn: 1...4))
        table.mouseDown(with: mouse(.leftMouseDown, table: table, row: 6, flags: .command))
        XCTAssertEqual(controller.results.selectedRows, IndexSet([1, 2, 3, 4, 6]))
        table.mouseDown(with: mouse(.leftMouseDown, table: table, row: 3, flags: .command))
        XCTAssertEqual(controller.results.selectedRows, IndexSet([1, 2, 4, 6]))

        // Right-clicking inside multi-selection keeps selection and builds multi-item menu.
        let multiMenu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: 2)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet([1, 2, 4, 6]))
        XCTAssertTrue(multiMenu.items.contains { $0.title == L10n.text("ctx.copyFiles", "4") })
        XCTAssertTrue(multiMenu.items.contains { $0.title == L10n.text("ctx.copyPaths", "4") })
        XCTAssertTrue(multiMenu.items.contains { $0.title == L10n.text("ctx.trashItems", "4") })

        // Right-clicking outside multi-selection collapses to that row.
        let singleMenu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: 8)))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integer: 8))
        XCTAssertTrue(singleMenu.items.contains { $0.title == L10n.text("ctx.copyFile") })

        // Cmd+A in focused SearchField selects text instead of hijacking list selection.
        controller.searchField.focus()
        let editor = try XCTUnwrap(controller.searchField.input.currentEditor() as? SearchEditor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(controller.handleKey(key(0, characters: "a", flags: .command, windowNumber: window.windowNumber)))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertEqual(controller.results.selectedRows, IndexSet(integer: 8))
    }

    func testCopyFileAndCopyPathSingleAndMultiSelection() throws {
        let (root, store, _) = try makeFixture(count: 5)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = savePasteboard()
        defer { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(saved) }

        let (controller, window, _) = try makeController(store: store)
        defer { window.close() }
        let oldLanguage = L10n.snapshotChinese
        L10n.snapshotChinese = true
        defer { L10n.snapshotChinese = oldLanguage }

        // Select rows 0..2 with Shift+Down.
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        let expectedItems = controller.results.selectedItems
        XCTAssertEqual(expectedItems.count, 3)

        // Cmd+C writes real file NSURLs without plain-text path override.
        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: .command)))
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.standardizedFileURL), expectedItems.map { URL(fileURLWithPath: $0.path).standardizedFileURL })
        XCTAssertNil(NSPasteboard.general.string(forType: .string))

        // Option+Cmd+C copies newline-joined paths.
        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: [.command, .option])))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), expectedItems.map(\.path).joined(separator: "\n"))

        // Shift+Cmd+C copies newline-joined names.
        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: [.command, .shift])))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), expectedItems.map(\.name).joined(separator: "\n"))

        // Missing file on disk is skipped when copying files; remaining valid files still copy.
        try FileManager.default.removeItem(atPath: expectedItems[1].path)
        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: .command)))
        let survivingURLs = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(survivingURLs?.map(\.standardizedFileURL), [expectedItems[0], expectedItems[2]].map { URL(fileURLWithPath: $0.path).standardizedFileURL })

        // Selected text in search editor still copies text normally with Cmd+C.
        controller.searchField.focus()
        let editor = try XCTUnwrap(controller.searchField.input.currentEditor() as? SearchEditor)
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: .command)))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "item")
    }

    func testUndoAndRedoSearchTypingWithoutRecyclingResults() throws {
        let (root, store, _) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, panel, _) = try makeController(store: store)
        defer { panel.close() }
        controller.recycleItems = { _, _ in XCTFail("Search editing must not recycle files") }
        controller.searchField.focus(selectAll: true)
        let editor = try XCTUnwrap(controller.searchField.input.currentEditor() as? NSTextView)
        editor.breakUndoCoalescing()
        editor.insertText("query", replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        XCTAssertEqual(editor.string, "query")
        XCTAssertTrue(panel.performKeyEquivalent(with: key(6, characters: "z", flags: .command)))
        XCTAssertEqual(editor.string, "item")
        XCTAssertTrue(panel.performKeyEquivalent(with: key(6, characters: "z", flags: [.command, .shift])))
        XCTAssertEqual(editor.string, "query")
        controller.results.onPointerSelection?()
        XCTAssertTrue(controller.browsingResults)
        _ = controller.handleKey(key(123))
        XCTAssertFalse(controller.browsingResults)
        controller.results.onPointerSelection?()
        XCTAssertTrue(controller.handleKey(key(51, flags: .command)))
        XCTAssertEqual(controller.searchField.text, "")
        XCTAssertFalse(controller.browsingResults)
    }

    func testBatchTrashRealRecycleAndPartialFailureHandling() throws {
        let (root, store, _) = try makeFixture(count: 6)
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, window, table) = try makeController(store: store)
        defer { window.close() }
        let oldLanguage = L10n.snapshotChinese
        L10n.snapshotChinese = true
        defer { L10n.snapshotChinese = oldLanguage }

        func trash() throws {
            let menu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: controller.results.selectedRow)))
            let item = try XCTUnwrap(menu.items.first { $0.tag == 7 })
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }

        // Recycling can temporarily take key status while the run loop is waiting.
        controller.hidePanel = nil
        // Select rows 1..3 and trash them with real NSWorkspace.shared.recycle.
        controller.results.select(1)
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        let firstBatch = controller.results.selectedItems
        XCTAssertEqual(firstBatch.count, 3)

        var trashedPaths: [String] = []
        let expectation = expectation(description: "real recycle")
        let defaultRecycle = controller.recycleItems
        controller.recycleItems = { urls, completion in
            defaultRecycle(urls) { result, error in
                for url in urls where error == nil || result[url] != nil {
                    trashedPaths.append(url.path)
                }
                completion(result, error)
                DispatchQueue.main.async { expectation.fulfill() }
            }
        }
        try trash()
        wait(for: [expectation], timeout: 10)
        for item in firstBatch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: item.path))
            XCTAssertTrue(trashedPaths.contains(item.path))
        }
        XCTAssertEqual(controller.results.result?.count, 3)
        XCTAssertEqual(controller.results.selectedRow, 1)
        XCTAssertEqual(controller.results.selectedItem?.name, "item04.txt")

        // Simulate partial failure: select remaining rows 0..2, succeed on 0 & 2, fail on 1.
        controller.results.select(0)
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        let remaining = controller.results.selectedItems
        XCTAssertEqual(remaining.count, 3)

        enum FakeError: Error { case denied }
        controller.recycleItems = { urls, completion in
            let ok: [URL: URL] = [
                urls[0]: URL(fileURLWithPath: "/tmp/trash-0"),
                urls[2]: URL(fileURLWithPath: "/tmp/trash-2")
            ]
            completion(ok, FakeError.denied)
        }
        try trash()
        XCTAssertEqual(controller.results.result?.count, 1)
        XCTAssertEqual(controller.results.selectedItem?.name, remaining[1].name)
        XCTAssertTrue(controller.footer.warning)
        XCTAssertEqual(controller.footer.text, L10n.text("trash.partialFailed", "2", "1"))

        // Simulate total failure on last item: item stays and warning is shown.
        controller.recycleItems = { _, completion in completion([:], FakeError.denied) }
        try trash()
        XCTAssertEqual(controller.results.result?.count, 1)
        XCTAssertTrue(controller.footer.warning)
        XCTAssertEqual(controller.footer.text, L10n.text("trash.failedSingle", remaining[1].name))

        // Offline items in selection are never recycled.
        let offlineItemRoot = FileManager.default.temporaryDirectory.appendingPathComponent("OilFindOffline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: offlineItemRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: offlineItemRoot) }
        try Data().write(to: offlineItemRoot.appendingPathComponent("item-offline.txt"))
        let offConfig = IndexConfig(rootPath: offlineItemRoot.path, indexSystemDirs: true)
        let offStore = IndexStore(scan: try XCTUnwrap(Scanner(config: offConfig, threads: 1).run()), config: offConfig)
        let offSource = SearchSource(id: "off", displayName: "Offline", isOnline: false, store: offStore)
        let offFound = try XCTUnwrap(MultiSearcher.search(Query.parse("item"), in: [offSource]))
        controller.present(SearchPresentation(offFound))
        var calledRecycle = false
        controller.recycleItems = { _, _ in calledRecycle = true }
        let offlineMenu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: controller.results.selectedRow)))
        XCTAssertFalse(try XCTUnwrap(offlineMenu.items.first { $0.tag == 7 }).isEnabled)
        XCTAssertFalse(calledRecycle)
    }

    func testRefreshPreservesMultiSelectionAndAllDeletedTransitionsToEmpty() throws {
        let (root, store, config) = try makeFixture(count: 6)
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, window, table) = try makeController(store: store)
        defer { window.close() }

        // Select rows 1, 3, 5 via Cmd+Click.
        controller.results.select(1)
        table.mouseDown(with: mouse(.leftMouseDown, table: table, row: 3, flags: .command))
        table.mouseDown(with: mouse(.leftMouseDown, table: table, row: 5, flags: .command))
        XCTAssertEqual(controller.results.selectedRows, IndexSet([1, 3, 5]))
        let keptPaths = [controller.results.item(at: 1)?.path, controller.results.item(at: 5)?.path].compactMap { $0 }

        // Remove row 3 externally and refresh: surviving multi-selected items stay selected.
        let removedPath = try XCTUnwrap(controller.results.item(at: 3)?.path)
        try FileManager.default.removeItem(atPath: removedPath)
        _ = IndexUpdater(config: config).apply([FSChange(path: removedPath)], to: store)
        let refreshed = try XCTUnwrap(Searcher.search(Query.parse("item"), options: .init(sort: .name, ascending: true), in: store))
        controller.results.refresh(refreshed)
        XCTAssertEqual(controller.results.selectedItems.map(\.path), keptPaths)

        // Trash all remaining items via context menu and verify empty state + safe selection.
        XCTAssertTrue(controller.handleKey(key(126, flags: .command)))
        XCTAssertTrue(controller.handleKey(key(125, flags: [.command, .shift])))
        XCTAssertEqual(controller.results.selectedCount, 5)
        let menu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: 2)))
        let trashMenuItem = try XCTUnwrap(menu.items.first { $0.title == L10n.text("ctx.trashItems", "5") })
        controller.recycleItems = { urls, completion in
            let mapped = Dictionary(uniqueKeysWithValues: urls.map { ($0, URL(fileURLWithPath: "/tmp/trashed-\($0.lastPathComponent)")) })
            completion(mapped, nil)
        }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(trashMenuItem.action), to: trashMenuItem.target, from: trashMenuItem))
        XCTAssertEqual(controller.results.result?.count, 0)
        XCTAssertTrue(controller.results.selectedRows.isEmpty)
        XCTAssertEqual(controller.results.selectedRow, -1)
    }

    func testMultiSelectOpenInvokesAllSelectedFilesWithoutShortCircuit() throws {
        let (root, store, _) = try makeFixture(count: 5)
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, panel, table) = try makeController(store: store)
        defer { panel.close() }

        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        let expected = controller.results.selectedItems.map { URL(fileURLWithPath: $0.path).standardizedFileURL }
        XCTAssertEqual(expected.count, 3)

        let submitted = expected.map { expectation(description: $0.lastPathComponent) }
        let failed = expectation(description: "Report two failures once after opening every file")
        controller.openURL = { url, finish in
            XCTAssertFalse(Thread.isMainThread)
            guard let index = expected.firstIndex(of: url.standardizedFileURL) else { XCTFail("Unexpected URL"); return }
            submitted[index].fulfill()
            finish(index == 0)
        }
        controller.onOpenFailure = { count in XCTAssertEqual(count, 2); failed.fulfill() }

        let menu = try XCTUnwrap(table.menu(for: mouse(.rightMouseDown, table: table, row: 1)))
        let open = try XCTUnwrap(menu.items.first { $0.tag == 0 && $0.isEnabled })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(open.action), to: open.target, from: open))
        XCTAssertFalse(panel.isVisible, "Submitting files must not wait for a press or fade animation")
        wait(for: submitted + [failed], timeout: 3, enforceOrder: true)
        XCTAssertFalse(panel.isVisible)
    }

    func testOpenRechecksSourceIdentityBeforeEachSubmission() throws {
        let (root, store, _) = try makeFixture(count: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let (otherRoot, replacement, _) = try makeFixture(count: 1)
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let offline = SearchSource(id: "external", displayName: "Offline", isOnline: false, store: replacement)
        let panel = SearchPanel(snapshot: true), controller = panel.searchController
        defer { panel.close() }
        try controller.prepareSnapshot(state: "results", query: "item", options: .init(), store: store,
                                       selection: 0, additionalSources: [offline])
        panel.makeKeyAndOrderFront(nil)
        var current = store
        controller.results.currentSource = { id in
            if id == offline.id { return offline }
            return SearchSource(id: id, displayName: "Disk", isOnline: true, store: current)
        }
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertEqual(controller.results.selectedCount, 3)
        let selected = controller.results.selectedItems.filter { $0.source.isOnline }.map(\.path)
        XCTAssertEqual(selected.count, 2)
        let first = expectation(description: "First file submitted")
        let skipped = expectation(description: "One offline item and one invalidated item reported together")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        controller.openURL = { url, finish in
            XCTAssertEqual(url.path, selected.first)
            first.fulfill()
            XCTAssertEqual(gate.wait(timeout: .now() + 3), .success)
            finish(true)
        }
        controller.onOpenFailure = { count in XCTAssertEqual(count, 2); skipped.fulfill() }
        XCTAssertTrue(panel.performKeyEquivalent(with: key(76, characters: "\r", windowNumber: panel.windowNumber)))
        wait(for: [first], timeout: 3)
        // Both old paths still exist, but the source now points at a different index.
        current = replacement
        gate.signal()
        wait(for: [skipped], timeout: 3)
    }

    func testBrowsingAfterCmdACollapsesSearchSelectionForFileCopy() throws {
        let (root, store, _) = try makeFixture(count: 5)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = savePasteboard()
        defer { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(saved) }

        let (controller, panel, _) = try makeController(store: store)
        defer { panel.close() }
        let editor = try XCTUnwrap(controller.searchField.input.currentEditor() as? SearchEditor)

        // Down -> Cmd+A -> Shift+Down -> Cmd+C must copy the selected files, not "item".
        XCTAssertTrue(controller.handleKey(key(125)))
        XCTAssertTrue(controller.browsingResults)
        XCTAssertTrue(controller.handleKey(key(0, characters: "a", flags: .command, windowNumber: panel.windowNumber)))
        XCTAssertFalse(controller.browsingResults)
        XCTAssertGreaterThan(editor.selectedRange().length, 0)

        XCTAssertTrue(controller.handleKey(key(125, flags: .shift)))
        XCTAssertTrue(controller.browsingResults)
        XCTAssertEqual(editor.selectedRange().length, 0)
        let expected = controller.results.selectedItems.map { URL(fileURLWithPath: $0.path).standardizedFileURL }
        XCTAssertEqual(expected.count, 2)

        XCTAssertTrue(controller.handleKey(key(8, characters: "c", flags: .command)))
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.standardizedFileURL), expected)
        XCTAssertNil(NSPasteboard.general.string(forType: .string))
    }
}
