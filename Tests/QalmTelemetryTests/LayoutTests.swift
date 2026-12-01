import QalmCore
import Testing
@testable import QalmTelemetry

/// Spec 0A: every leaf has exactly one home page; every category has a page; N leaves are never shown.
@Suite struct LayoutTests {
    @Test func thirteenPagesInRailOrder() {
        #expect(TelemetryPage.all.count == 13)
        #expect(TelemetryPage.all.map(\.code) == ["PFD", "ELEC", "TEMP", "ENG", "MEM", "STOR", "COM", "PERI", "DSP", "AUD", "INPT", "SYS", "SEC"])
        #expect(Set(TelemetryPage.all.map(\.id)).count == 13)
    }

    @Test func everyCategoryHasExactlyOnePage() {
        for category in MetricCategory.allCases {
            let pages = TelemetryPage.dataPages.filter { $0.category == category }
            #expect(pages.count == 1, "category \(category)")
        }
        #expect(TelemetryPage.dataPages.count == MetricCategory.allCases.count)
    }

    /// The test the spec asks for: walk the taxonomy and place every verified leaf on exactly one page.
    @Test func everyVerifiedLeafIsOnExactlyOnePage() {
        let placements = TelemetryLayout.placements
        var checked = 0
        for leaf in MetricTaxonomy.leaves where leaf.status == .verified {
            let pages = placements[leaf.id] ?? []
            #expect(pages.count == 1, "\(leaf.id) is on \(pages.count) pages")
            #expect(pages.first == .category(leaf.category), "\(leaf.id) is on the wrong page")
            checked += 1
        }
        #expect(checked == 203, "the taxonomy has 203 verified leaves")
    }

    @Test func unverifiedLeavesAreOnOnePageAndNotAvailableLeavesOnNone() {
        let placements = TelemetryLayout.placements
        for leaf in MetricTaxonomy.leaves {
            let count = placements[leaf.id]?.count ?? 0
            switch leaf.status {
            case .verified, .unverified: #expect(count == 1, "\(leaf.id)")
            case .notAvailable: #expect(count == 0, "\(leaf.id) is N and must never be shown")
            }
        }
        #expect(TelemetryLayout.placements.count == 203 + 26)
    }

    @Test func noLeafIsListedTwiceWithinAPage() {
        for category in MetricCategory.allCases {
            let ids = TelemetryLayout.sections(for: category).flatMap(\.ids)
            #expect(ids.count == Set(ids).count, "\(category)")
        }
    }

    @Test func sectionsFollowTheSubBranches() {
        let power = TelemetryLayout.sections(for: .power).map(\.title)
        #expect(power == ["Charge", "Health", "Electrical", "System power", "Adapter and charging", "Policy"])
        #expect(TelemetryLayout.page(of: "battery.power") == .category(.power))
        #expect(TelemetryLayout.page(of: "thermal.fan") == nil)
        #expect(TelemetryLayout.page(of: "nonsense.leaf") == nil)
    }

    @Test func overviewAndHeaderOnlyReferenceTaxonomyLeaves() {
        for id in TelemetryLayout.overviewIDs + TelemetryLayout.headerIDs + Array(TelemetryLayout.fastIDs) {
            #expect(MetricTaxonomy.contains(id), "\(id) is not in the taxonomy")
        }
        for id in AnnunciatorLamp.sourceIDs { #expect(MetricTaxonomy.contains(id), "\(id)") }
    }

    @Test func snapshotCategoriesOfOverview() {
        #expect(TelemetryPage.overview.snapshotCategories == [.power, .thermal, .compute, .memory, .connectivity])
        #expect(TelemetryPage.category(.display).snapshotCategories == [.display])
    }

    // MARK: PageContent

    @Test func aPageListsOnlyMetricsPresentInTheCatalogue() {
        let catalog = [Catalog.power, Catalog.percent, Catalog.cpu]
        let power = PageContent.sections(page: .category(.power), catalog: catalog, filter: "")
        #expect(power.flatMap { $0.descriptors.map(\.id) } == ["battery.percent", "battery.power"])
        #expect(PageContent.sections(page: .category(.memory), catalog: catalog, filter: "").isEmpty)
        #expect(PageContent.hasData(page: .category(.power), catalog: catalog))
        #expect(!PageContent.hasData(page: .category(.security), catalog: catalog))
    }

    @Test func aMetricUnknownToTheTaxonomyGoesToOther() {
        let odd = Catalog.descriptor("battery.mystery", .none)
        let oddDescriptor = MetricDescriptor(id: odd.id, category: .power, title: odd.title, shortLabel: "ODD", unit: .none,
                                             source: .publicAPI("x"), maxDemand: .live)
        let sections = PageContent.sections(page: .category(.power), catalog: [oddDescriptor], filter: "")
        #expect(sections.map(\.title) == ["Other"])
    }

    @Test func notAvailableLeavesAreNeverShown() {
        let fan = MetricDescriptor(id: "thermal.fan", category: .thermal, title: "Fan", shortLabel: "FAN", unit: .none,
                                   source: .publicAPI("x"), maxDemand: .live)
        #expect(PageContent.sections(page: .category(.thermal), catalog: [fan], filter: "").isEmpty)
        #expect(PageContent.sections(page: .overview, catalog: [fan], filter: "fan").isEmpty)
    }

    @Test func filterSearchesAllPagesByNameAndID() {
        let catalog = Catalog.small
        let byTitle = PageContent.sections(page: .category(.memory), catalog: catalog, filter: "cpu")
        #expect(byTitle.count == 1)
        #expect(byTitle[0].descriptors.map(\.id).contains("cpu.load.total"))
        let byID = PageContent.sections(page: .overview, catalog: catalog, filter: "BATTERY.pow")
        #expect(byID[0].descriptors.map(\.id) == ["battery.power"])
        #expect(PageContent.sections(page: .overview, catalog: catalog, filter: "zzz").isEmpty)
    }

    @Test func overviewIDsAreTheOnesInTheCatalogue() {
        let ids = PageContent.ids(page: .overview, catalog: Catalog.small, filter: "")
        #expect(Set(ids) == ["battery.power", "battery.percent", "cpu.load.total", "cpu.load.perCore"])
    }

    // MARK: Heroes (spec 5.2)

    @Test func overviewListIsTheSpecList() {
        #expect(TelemetryLayout.overviewIDs.count == 38)
        #expect(Set(TelemetryLayout.overviewIDs).count == 38)
        #expect(TelemetryLayout.overviewIDs.first == "power.systemIn")
        #expect(TelemetryLayout.overviewIDs.last == "network.up")
    }

    @Test func everyHeroIDIsATaxonomyLeafThatIsShown() {
        for page in TelemetryPage.all {
            let ids = TelemetryLayout.heroIDs(for: page) + TelemetryLayout.heroExtras(for: page)
            let hero = TelemetryLayout.heroIDs(for: page)
            #expect(hero.count == Set(hero).count, "\(page.code) lists a hero ID twice")
            for id in ids {
                let leaf = MetricTaxonomy.leaf(id)
                #expect(leaf != nil, "\(id) on \(page.code) is not a taxonomy leaf")
                #expect(leaf?.status != .notAvailable, "\(id) is N")
            }
        }
        for id in TelemetryLayout.glanceIDs.values { #expect(MetricTaxonomy.contains(id)) }
        for id in TelemetryLayout.overviewIDs { #expect(MetricTaxonomy.contains(id), "\(id)") }
    }

    @Test func claimedIDsBelongToTheirPageAndNeverDropAMetric() {
        let catalog = MetricTaxonomy.leaves.filter { $0.status != .notAvailable }.map { Catalog.descriptor($0.id) }
        for page in TelemetryPage.dataPages {
            let claimed = TelemetryLayout.claimed(by: page)
            for id in claimed { #expect(TelemetryLayout.page(of: id) == page, "\(id) is claimed by \(page.code)") }
            // Everything the page lists is either a tile or drawn (and selectable) by the hero.
            let listed = Set(PageContent.sections(page: page, catalog: catalog, filter: "").flatMap { $0.descriptors.map(\.id) })
            let tiles = Set(PageContent.tileSections(page: page, catalog: catalog, filter: "").flatMap { $0.descriptors.map(\.id) })
            let reticle = PageContent.reticleIDs(page: page, catalog: catalog, filter: "")
            #expect(tiles.isDisjoint(with: claimed))
            for id in listed { #expect(tiles.contains(id) || reticle.contains(id), "\(id) vanished from \(page.code)") }
            #expect(reticle.count == Set(reticle).count, "\(page.code) reticle repeats")
        }
        #expect(TelemetryLayout.claimed(by: .overview).isEmpty)
    }

    @Test func reticleLeadsWithTheHeroAndSubscriptionAddsExtras() {
        let ids: [MetricID] = ["cpu.load.perCore", "cpu.load.user", "thermal.pCluster", "cpu.coreMap"]
        let catalog = ids.map { Catalog.descriptor($0) }
        let page = TelemetryPage.category(.compute)
        let reticle = PageContent.reticleIDs(page: page, catalog: catalog, filter: "")
        #expect(reticle.first == "cpu.load.perCore")
        #expect(reticle.contains("cpu.load.user"))
        let subscribed = PageContent.ids(page: page, catalog: catalog, filter: "")
        #expect(subscribed.contains("thermal.pCluster"))
        #expect(!PageContent.sections(page: page, catalog: catalog, filter: "").flatMap { $0.descriptors.map(\.id) }.contains("thermal.pCluster"))
        // Filtering ignores heroes: every match is a tile.
        #expect(PageContent.reticleIDs(page: page, catalog: catalog, filter: "cpu") == PageContent.ids(page: page, catalog: catalog, filter: "cpu"))
        // A page with only extras present still counts as empty.
        #expect(!PageContent.hasData(page: .category(.power), catalog: [Catalog.descriptor("cpu.power.p")]))
    }

    // MARK: Reticle

    @Test func reticleMovesInAGrid() {
        #expect(Reticle.move(from: nil, count: 6, columns: 3, .right) == 0)
        #expect(Reticle.move(from: 0, count: 6, columns: 3, .right) == 1)
        #expect(Reticle.move(from: 5, count: 6, columns: 3, .right) == 5)
        #expect(Reticle.move(from: 0, count: 6, columns: 3, .left) == 0)
        #expect(Reticle.move(from: 1, count: 6, columns: 3, .down) == 4)
        #expect(Reticle.move(from: 4, count: 6, columns: 3, .down) == 4)
        #expect(Reticle.move(from: 4, count: 6, columns: 3, .up) == 1)
        #expect(Reticle.move(from: 1, count: 6, columns: 3, .up) == 1)
        #expect(Reticle.move(from: 2, count: 0, columns: 3, .down) == nil)
        #expect(Reticle.move(from: 9, count: 6, columns: 3, .down) == 0)
        #expect(Reticle.move(from: 0, count: 3, columns: 0, .down) == 1)
    }
}
