import XCTest
@testable import Codeg

final class ConversationListingTests: XCTestCase {
    private func item(_ id: Int, parent: Int? = nil, source: String? = nil,
                      created: Int = 1, updated: Int = 1, pinned: Int? = nil,
                      title: String = "", snippet: String? = nil) throws -> DbConversationSummary {
        func stamp(_ day: Int) -> String { "2026-12-0\(day)T12:00:00Z" }
        var data: [String: Any] = [
            "id": id, "folder_id": 1, "agent_type": "grok", "title": title,
            "created_at": stamp(created), "updated_at": stamp(updated),
        ]
        data["parent_id"] = parent
        data["source"] = source
        data["pinned_at"] = pinned.map(stamp)
        data["search_snippet"] = snippet
        return try CodegJSON.decoder.decode(DbConversationSummary.self, from: JSONSerialization.data(withJSONObject: data))
    }

    func testDeletingSelectedChatChoosesMostRecentVisibleRoot() throws {
        let rows = try [item(1, updated: 5), item(2, updated: 2), item(3, updated: 4),
                        item(4, parent: 1, updated: 7), item(5, source: "personal_agent", updated: 8)]
        XCTAssertEqual(ConversationListing(rows).nextAfterDeleting(1)?.id, 3)
    }

    func testDeletingOnlyChatLeavesNoSelection() throws {
        XCTAssertNil(ConversationListing([try item(1)]).nextAfterDeleting(1))
    }

    func testAssistantAndOrphanNeverBecomeRoots() throws {
        let items = try [item(1), item(2, source: "personal_agent", pinned: 9), item(3, parent: 2),
                         item(4, parent: 99), item(5, parent: 1, source: "personal_agent")]
        let listing = ConversationListing(items)
        XCTAssertEqual(listing.roots.map(\.id), [1])
        XCTAssertTrue(listing.pinned.isEmpty)
        XCTAssertNil(listing.children[1])
        let search = ConversationListing(items, query: "body", hits: Array(items.dropFirst()))
        XCTAssertTrue(search.roots.isEmpty)
    }

    func testBucketsUseIndependentSortKeysAndDescendingId() throws {
        let listing = try ConversationListing([
            item(1, created: 5, updated: 2), item(2, created: 2, updated: 5),
            item(3, created: 5, updated: 2), item(4, created: 5, updated: 3),
            item(5, created: 3, updated: 5), item(6, pinned: 4), item(7, pinned: 4), item(8, pinned: 2),
            item(9, parent: 1, created: 3, updated: 9, pinned: 9),
            item(10, parent: 1, created: 3), item(11, parent: 1, created: 2),
        ])
        XCTAssertEqual(listing.pinned.map(\.id), [7, 6, 8])
        XCTAssertEqual(listing.recent.map(\.id), [5, 2, 4, 3, 1])
        XCTAssertEqual(listing.projects.map(\.id), [4, 3, 1, 5, 2])
        XCTAssertEqual(listing.children[1]?.map(\.id), [10, 9, 11])
    }

    func testSearchRetainsAncestorsAndDeduplicatesRemoteSnippet() throws {
        let items = try [item(1), item(2, parent: 1), item(3, parent: 2, title: "Title"), item(4, parent: 1)]
        let local = ConversationListing(items, query: "title")
        XCTAssertEqual(local.roots.map(\.id), [1])
        XCTAssertEqual(local.children[1]?.map(\.id), [2])
        let hit = try item(3, parent: 2, snippet: "body")
        let remote = ConversationListing(items, query: "body", hits: [hit, hit])
        XCTAssertEqual(remote.roots.map(\.id), [1])
        XCTAssertEqual(remote.children[2]?.map(\.id), [3])
        XCTAssertEqual(remote.children[2]?.first?.searchSnippet, "body")
    }

    func testTreeLayoutUnifiesSameLevelChevronSlotAndShiftsDescendantsPerLevel() throws {
        let items = try [
            item(1, updated: 5, title: "parent"),
            item(2, parent: 1, created: 4, title: "child"),
            item(3, parent: 2, created: 3, title: "grandchild"),
            item(4, updated: 4, title: "leaf sibling"),
        ]
        let listing = ConversationListing(items)
        let expanded: Set<Int> = [1, 2]

        for metrics in [ConversationTreeMetrics.sidebar, ConversationTreeMetrics.list] {
            let parentRows = ConversationTreeLayout.rows(
                root: try XCTUnwrap(listing.roots.first(where: { $0.id == 1 })),
                listing: listing,
                expanded: expanded,
                hasFolderRootGuide: false,
                metrics: metrics
            )
            let leafRows = ConversationTreeLayout.rows(
                root: try XCTUnwrap(listing.roots.first(where: { $0.id == 4 })),
                listing: listing,
                expanded: expanded,
                hasFolderRootGuide: false,
                metrics: metrics
            )

            XCTAssertEqual(parentRows.map(\.id), [1, 2, 3])
            XCTAssertEqual(leafRows.map(\.id), [4])

            // Same-level root siblings share the exact same chevron slot and content leading X.
            let rootWithChildren = parentRows[0]
            let rootWithoutChildren = leafRows[0]
            XCTAssertTrue(rootWithChildren.showsChevron)
            XCTAssertFalse(rootWithoutChildren.showsChevron)
            XCTAssertEqual(rootWithChildren.chevronSlotLeadingX, rootWithoutChildren.chevronSlotLeadingX)
            XCTAssertEqual(rootWithChildren.chevronSlotWidth, rootWithoutChildren.chevronSlotWidth)
            XCTAssertEqual(rootWithChildren.contentLeadingX, rootWithoutChildren.contentLeadingX)

            // Descendants shift right by depthStep per level and draw parent-child vertical guide lines.
            let child = parentRows[1]
            let grandchild = parentRows[2]
            XCTAssertEqual(child.depth, 1)
            XCTAssertEqual(grandchild.depth, 2)
            XCTAssertEqual(child.contentLeadingX - rootWithChildren.contentLeadingX, metrics.depthStep)
            XCTAssertEqual(grandchild.contentLeadingX - child.contentLeadingX, metrics.depthStep)

            XCTAssertEqual(rootWithChildren.ancestorGuideXs, [])
            XCTAssertTrue(rootWithChildren.showsOwnSubtreeStem)
            XCTAssertEqual(child.ancestorGuideXs, [rootWithChildren.ownGuideX])
            XCTAssertTrue(child.showsOwnSubtreeStem)
            XCTAssertEqual(grandchild.ancestorGuideXs, [rootWithChildren.ownGuideX, child.ownGuideX])
            XCTAssertFalse(grandchild.showsOwnSubtreeStem)
            XCTAssertNil(rootWithChildren.folderGuideX)
            XCTAssertNil(child.folderGuideX)
            XCTAssertNil(grandchild.folderGuideX)
        }
    }

    func testTreeLayoutFolderRootGuideCoversAllFolderRowsAndDescendants() throws {
        let items = try [
            item(10, updated: 5, title: "folder root"),
            item(11, parent: 10, created: 4, title: "folder child"),
            item(12, parent: 11, created: 3, title: "folder grandchild"),
        ]
        let listing = ConversationListing(items)
        let root = try XCTUnwrap(listing.roots.first)
        let normalRows = ConversationTreeLayout.rows(
            root: root,
            listing: listing,
            expanded: [10, 11],
            hasFolderRootGuide: false,
            metrics: .sidebar
        )
        let folderRows = ConversationTreeLayout.rows(
            root: root,
            listing: listing,
            expanded: [10, 11],
            hasFolderRootGuide: true,
            metrics: .sidebar
        )

        XCTAssertEqual(folderRows.count, 3)
        for (normal, folder) in zip(normalRows, folderRows) {
            XCTAssertEqual(folder.folderGuideX, ConversationTreeMetrics.sidebar.folderGuideX)
            XCTAssertEqual(folder.contentLeadingX - normal.contentLeadingX, ConversationTreeMetrics.sidebar.folderIndent)
            for ancestorX in folder.ancestorGuideXs {
                XCTAssertGreaterThan(ancestorX, ConversationTreeMetrics.sidebar.folderGuideX)
            }
        }
    }

    func testTreeLayoutSearchModeAndDepthClampingPreserveParentIdTree() throws {
        let items = try [
            item(1, title: "r"),
            item(2, parent: 1, title: "c1"),
            item(3, parent: 2, title: "c2"),
            item(4, parent: 3, title: "c3"),
            item(5, parent: 4, title: "c4"),
            item(6, parent: 5, title: "c5"),
            item(7, parent: 6, title: "c6"),
            item(8, parent: 7, title: "target-deep"),
        ]
        let searchListing = ConversationListing(items, query: "target-deep")
        let root = try XCTUnwrap(searchListing.roots.first)
        let rows = ConversationTreeLayout.rows(
            root: root,
            listing: searchListing,
            expanded: [],
            hasFolderRootGuide: false,
            metrics: .sidebar
        )

        XCTAssertEqual(rows.map(\.id), [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertTrue(rows.allSatisfy { !$0.showsChevron })
        XCTAssertEqual(rows.last?.depth, 7)
        XCTAssertEqual(rows.last?.visualDepth, ConversationTreeMetrics.sidebar.maxVisualDepth)
        XCTAssertEqual(rows.last?.ancestorGuideXs.count, ConversationTreeMetrics.sidebar.maxVisualDepth)
    }
}
