@testable import AppFeature
import CoreGraphics
import Foundation
import Testing

/// E.4: the Mosaic's month layout (U13, U16).
struct MosaicLayoutTests {
    /// Each moment on a day of its own unless `sameDay`.
    private func moments(_ count: Int, large: Set<Int> = [], sameDay: Bool = false) -> [MosaicLayout.Moment] {
        (0..<count).map { index in
            MosaicLayout.Moment(
                id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!, prefersLarge: large.contains(index),
                day: sameDay ? 20_261_204 : 20_261_231 - index
            )
        }
    }

    @Test func theSameMomentsAlwaysGiveTheSameLayout() {
        let month = moments(23, large: [2, 9, 15])
        #expect(MosaicLayout.chapter(month, width: 402) == MosaicLayout.chapter(month, width: 402))
    }

    @Test func everyMomentGetsOnePieceInOrderOfItsBlock() {
        for count in 0...40 {
            let month = moments(count, large: [1, 7])
            let chapter = MosaicLayout.chapter(month, width: 402)
            #expect(Set(chapter.tiles.map(\.id)) == Set(month.map(\.id)))
            #expect(chapter.tiles.count == count)
            #expect(MosaicLayout.blocks(month).map(\.count).reduce(0, +) == count)
        }
    }

    /// N28: every block gets a label above it in its lane, the pieces below it; nothing overlaps.
    @Test func eachBlockHasItsLabelAboveIt() {
        let month = moments(17, large: [3])
        let plain = MosaicLayout.chapter(month, width: 402)
        let labeled = MosaicLayout.chapter(month, width: 402, labelHeight: 20)
        #expect(plain.blocks.isEmpty)
        #expect(labeled.blocks.map(\.ids.count) == MosaicLayout.blocks(month).map(\.count))
        #expect(labeled.blocks.flatMap(\.ids).sorted { $0.uuidString < $1.uuidString } == month.map(\.id))
        #expect(labeled.height == plain.height + 20 * CGFloat(labeled.blocks.count))
        let frames = Dictionary(uniqueKeysWithValues: labeled.tiles.map { ($0.id, $0.frame) })
        for slot in labeled.blocks {
            #expect(slot.label.height == 20)
            for id in slot.ids { #expect(frames[id]!.minY >= slot.label.maxY) }
        }
        // On iPad the blocks go side by side, each label in its own lane.
        let wide = MosaicLayout.chapter(month, width: 1024, labelHeight: 20)
        #expect(Set(wide.blocks.map(\.label.minX)).count == MosaicLayout.lanes(width: 1024))
    }

    /// P15.7: a busy day is many short rows, so only those near the screen are made; every piece once, the label once.
    @MainActor @Test func aBusyDayIsManyRows() {
        let month = moments(100, sameDay: true)
        let layout = MosaicLayout.chapter(month, width: 402, labelHeight: 20)
        let rows = MosaicMonths.blockRows(layout, lanes: 1)
        #expect(rows.count == MosaicLayout.blocks(month).count && rows.allSatisfy { (1...3).contains($0.tiles.count) })
        #expect(rows.flatMap(\.tiles).map(\.id) == layout.tiles.map(\.id))
        #expect(rows.compactMap(\.label).count == 1 && rows[0].label != nil)
        #expect(abs(rows.map(\.height).reduce(0, +) - layout.height) < 0.01)
        #expect(rows.allSatisfy { row in row.tiles.allSatisfy { $0.frame.minY >= 0 && $0.frame.maxY <= row.height } })
    }

    /// A day's label once: blocks that bring no new day go without one and take no room for it.
    @Test func aDayIsLabeledOnce() {
        let month = moments(9, sameDay: true)
        let plain = MosaicLayout.chapter(month, width: 402)
        let labeled = MosaicLayout.chapter(month, width: 402, labelHeight: 20)
        #expect(MosaicLayout.blocks(month).count > 1)
        #expect(labeled.blocks.count == 1)
        #expect(labeled.blocks[0].ids == Array(labeled.tiles.prefix(labeled.blocks[0].ids.count)).map(\.id))
        #expect(labeled.height == plain.height + 20)
    }

    @Test func onlyAMonthOfOneHasASinglePiece() {
        #expect(MosaicLayout.blocks(moments(1)) == [.single])
        for count in 2...40 {
            #expect(!MosaicLayout.blocks(moments(count, large: [0, 3, 8])).contains(.single), "\(count) moments")
        }
        #expect(MosaicLayout.blocks(moments(2)).count == 1)
        if case .wide = MosaicLayout.blocks(moments(2))[0] {} else { Issue.record("two moments are a wide and a tall piece") }
    }

    @Test func aFavoriteOrVideoTakesItsBlocksLargerPiece() {
        // One block per month of two or three; across many months the large moment, last in time, has the
        // biggest piece whenever the block has a bigger one.
        for base in 0..<40 {
            for count in 2...3 {
                let month = (0..<count).map { index in
                    MosaicLayout.Moment(
                        id: UUID(uuidString: String(format: "%08d-0000-0000-0000-%012d", base, index + 1))!, prefersLarge: index == count - 1
                    )
                }
                let blocks = MosaicLayout.blocks(month)
                #expect(blocks.count == 1)
                #expect(blocks != [.trio], "a favorite or video never gets three small pieces")
                let tiles = MosaicLayout.chapter(month, width: 402).tiles
                let area = { (tile: MosaicLayout.Tile) in tile.frame.width * tile.frame.height }
                #expect(tiles.max { area($0) < area($1) }?.id == month[count - 1].id)
            }
        }
    }

    @Test func piecesStayOnScreenTiltGentlyAndDoNotOverlap() {
        let month = moments(30, large: [0, 4, 11, 20])
        let chapter = MosaicLayout.chapter(month, width: 402)
        for tile in chapter.tiles {
            #expect(tile.frame.minX >= MosaicLayout.margin && tile.frame.maxX <= 402 - MosaicLayout.margin)
            #expect(abs(tile.tilt) <= MosaicLayout.maximumTilt)
            #expect(tile.frame.maxY <= chapter.height)
        }
        for (index, tile) in chapter.tiles.enumerated() {
            for other in chapter.tiles[(index + 1)...] {
                #expect(!tile.frame.intersects(other.frame), "\(tile.frame) overlaps \(other.frame)")
            }
        }
    }

    @Test func anIPadPutsBlocksSideBySideAtAboutIPhoneSize() {
        #expect(MosaicLayout.lanes(width: 402) == 1 && MosaicLayout.lanes(width: 375) == 1)
        #expect(MosaicLayout.lanes(width: 820) == 2 && MosaicLayout.lanes(width: 744) == 2)
        #expect(MosaicLayout.lanes(width: 1180) == 3 && MosaicLayout.lanes(width: 1366) == 3)
        let month = moments(30, large: [0, 4, 11, 20])
        for width in [820.0, 1180, 1366] {
            let chapter = MosaicLayout.chapter(month, width: width)
            #expect(chapter.tiles.count == 30)
            #expect(chapter.tiles.allSatisfy { $0.frame.minX >= MosaicLayout.margin && $0.frame.maxX <= width - MosaicLayout.margin })
            #expect(chapter.tiles.map(\.frame.width).max()! < 300, "pieces stay about iPhone size")
            for (index, tile) in chapter.tiles.enumerated() {
                #expect(chapter.tiles[(index + 1)...].allSatisfy { !$0.frame.intersects(tile.frame) })
            }
            #expect(chapter.height < MosaicLayout.chapter(month, width: 402).height)
        }
    }

    @Test func aFeatureBlockMatchesTheDesign() {
        // U13 on a 402 pt screen: the big piece about 2 of 3 columns, the small ones a column each.
        let (cells, height) = MosaicLayout.cells(.feature(mirrored: false), unit: (402 - 24 - 16) / 3)
        #expect(abs(cells[0].width - 249.33) < 0.1 && cells[1].minX > cells[0].maxX)
        #expect(abs(height - cells[0].height) < 0.01)
        let (mirrored, _) = MosaicLayout.cells(.feature(mirrored: true), unit: (402 - 24 - 16) / 3)
        #expect(mirrored[0].maxX > mirrored[1].maxX && mirrored[1].minX == 0)
    }
}

/// U16/H.9: as many videos loop at once as Motion says (four here), the first on screen; the next takes over when one
/// leaves.
@MainActor
struct TileMotionTests {
    /// N9: Playing at once Off: the screen's switch on, still nothing plays.
    @Test func offPlaysNone() {
        let loops = TileMotion()
        loops.isOn = true
        loops.limit = TilesAtOnce.off.count(thermal: .nominal)
        let id = UUID()
        loops.setOnScreen(id, true)
        #expect(!loops.plays(id))
    }

    @Test func theFirstFourVideosOnScreenLoop() {
        let loops = TileMotion()
        loops.isOn = true
        let ids = (0..<5).map { _ in UUID() }
        for id in ids { loops.setOnScreen(id, true) }
        #expect(ids.map(loops.plays) == [true, true, true, true, false])
        loops.setOnScreen(ids[1], false)
        #expect(ids.map(loops.plays) == [true, false, true, true, true])
        loops.setOnScreen(ids[1], true)
        #expect(!loops.plays(ids[1]))
        // The screen's Motion off (or Reduce Motion, Low Power): none plays on its own.
        loops.isOn = false
        #expect(!ids.contains(where: loops.plays))
    }

    @Test func motionSettingsStartOnAndReadOlderSettings() throws {
        #expect(MotionScreen.allCases.allSatisfy { MotionSettings()[$0] })
        let old = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"appearance":"dark","higherContrast":false}"#.utf8))
        #expect(old.motion == MotionSettings())
        var settings = MotionSettings()
        settings[.map] = false
        #expect(!settings.map && settings.search)
        #expect(old.motion.atOnce == .automatic)
        // Fonts chosen in an earlier version are left behind; the rest of the settings still read.
        let withFonts = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"appearance":"dark","fonts":{"ru":{"heading":"rubik"}}}"#.utf8))
        #expect(withFonts.appearance == .dark)
    }

    /// Playing at once (Andrew, 2026-11-18): the chosen count, fewer while the iPhone is hot.
    @Test func playingAtOnceFollowsTheSettingAndTheHeat() {
        #expect(TilesAtOnce.eight.count(thermal: .nominal) == 8)
        #expect(TilesAtOnce.twelve.count(thermal: .fair) == 12)
        #expect(TilesAtOnce.all.count(thermal: .nominal) == .max)
        #expect(TilesAtOnce.all.count(thermal: .serious) == 4)
        #expect(TilesAtOnce.four.count(thermal: .critical) == 1)
        // N9: Off plays none, whatever the heat.
        #expect(TilesAtOnce.off.count(thermal: .nominal) == 0)
        #expect(TilesAtOnce.off.count(thermal: .critical) == 0)
        #expect([4, 8, 12].contains(TilesAtOnce.automatic.count(thermal: .nominal)))
        let loops = TileMotion()
        loops.isOn = true
        loops.limit = 8
        let ids = (0..<9).map { _ in UUID() }
        for id in ids { loops.setOnScreen(id, true) }
        #expect(ids.filter(loops.plays).count == 8 && !loops.plays(ids[8]))
    }

    @Test func aMomentShownTwiceKeepsPlayingWhileOneTileStays() {
        let loops = TileMotion()
        loops.isOn = true
        let id = UUID()
        loops.setOnScreen(id, true) // Today's hero
        loops.setOnScreen(id, true) // its tile in the month
        loops.setOnScreen(id, false)
        #expect(loops.plays(id))
        loops.setOnScreen(id, false)
        #expect(!loops.plays(id))
    }

    @Test func aTileCopyIsNamedAfterItsVideo() {
        #expect(LoopPreviews.path(for: "originals/c4/c4949e7f.mov") == "cache/loops/c4949e7f.mp4")
    }
}

/// N28: the days over a Mosaic block, in the month's own date format.
@MainActor
struct MosaicDaysLabelTests {
    @Test func oneDayOrSeveralInTheirLanguage() {
        #expect(MosaicMonths.days([20260204], locale: Locale(identifier: "ru")) == "4 февраля")
        #expect(MosaicMonths.days([20260204, 20260202, 20260204], locale: Locale(identifier: "ru")) == "2, 4 февраля")
        #expect(MosaicMonths.days([20260204, 20260202], locale: Locale(identifier: "en")) == "February 2, 4")
        #expect(MosaicMonths.days([20260204, 20260202], locale: Locale(identifier: "de")) == "2., 4. Februar")
        #expect(MosaicMonths.days([20260204, 20260202], locale: Locale(identifier: "ja")) == "2月2、4日")
        #expect(MosaicMonths.days([]).isEmpty)
    }

    @Test func theLineMarksEachYearOnce() {
        #expect(MonthScrubber.month(at: -5, track: 100, count: 5) == 0)
        #expect(MonthScrubber.month(at: 49, track: 100, count: 5) == 2)
        #expect(MonthScrubber.month(at: 500, track: 100, count: 5) == 4)
    }

    /// §X8 C: the date tab goes down with the block of days across the top edge, never back up as the list scrolls
    /// down, and names the month at the top.
    @MainActor @Test func theDateTabFollowsTheBlockAtTheTop() {
        let progress = ScrollProgress()
        progress.months = [202612, 202611, 202610, 202609]
        #expect(progress.value == 0)
        // The second of November's two blocks, halfway through.
        progress.row(202611 * ScrollProgress.blocksPerMonth + 0, blocks: 2, at: CGRect(x: 0, y: -400, width: 400, height: 200))
        progress.row(202611 * ScrollProgress.blocksPerMonth + 1, blocks: 2, at: CGRect(x: 0, y: -100, width: 400, height: 200))
        progress.row(202610 * ScrollProgress.blocksPerMonth + 0, blocks: 1, at: CGRect(x: 0, y: 100, width: 400, height: 300))
        progress.scrolled(toBottom: 5000, visible: 800)
        #expect(progress.month == 202611)
        #expect(abs(progress.value - (1 + 1.5 / 2) / 4) < 0.002)
        var last = progress.value
        for y in stride(from: 100.0, through: -290, by: -15) {
            progress.row(202611 * ScrollProgress.blocksPerMonth + 1, blocks: 2, at: CGRect(x: 0, y: y - 200, width: 400, height: 200))
            progress.row(202610 * ScrollProgress.blocksPerMonth + 0, blocks: 1, at: CGRect(x: 0, y: y, width: 400, height: 300))
            #expect(progress.value >= last)
            last = progress.value
        }
        #expect(progress.month == 202610)
        progress.scrolled(toBottom: 0, visible: 800)
        #expect(progress.value == 1, "the very bottom")
    }
}
