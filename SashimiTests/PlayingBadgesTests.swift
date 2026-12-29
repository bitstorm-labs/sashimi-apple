import AVFoundation
import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// The line under the player's clock (#1242): what is really playing, and
/// nothing that isn't known.
@MainActor
final class PlayingBadgesTests: XCTestCase {
    private func stream(_ json: String) throws -> MediaStream {
        try JSONDecoder().decode(MediaStream.self, from: Data(json.utf8))
    }

    /// A 4K Dolby Vision film in E-AC-3 Atmos, untouched, on a screen that
    /// shows everything, before the player has said anything.
    private func film() throws -> PlayingFacts {
        var facts = PlayingFacts()
        facts.video = .untouched
        facts.audio = .untouched
        facts.sourceVideo = try stream(#"{"Type":"Video","Codec":"hevc","Width":3840,"Height":1600,"VideoRangeType":"DOVIWithHDR10"}"#)
        facts.sourceAudio = try stream(
            #"{"Type":"Audio","Codec":"eac3","Channels":6,"Profile":"Dolby Digital Plus + Dolby Atmos"}"#
        )
        facts.display = [.dolbyVision, .hdr10, .hlg]
        return facts
    }

    private func line(_ facts: PlayingFacts) -> String? { PlayingBadges.make(for: facts).text() }

    // MARK: Picture

    func testAnUntouchedFileShowsWhatItHolds() throws {
        XCTAssertEqual(line(try film()), "4K · Dolby Vision · Atmos")
    }

    func testTheRangeIsTheBestTheScreenShows() throws {
        var facts = try film()
        facts.display = [.hdr10]
        XCTAssertEqual(line(facts), "4K · HDR10 · Atmos")
        facts.display = []
        XCTAssertEqual(line(facts), "4K · Atmos")
    }

    func testHDR10PlusNeedsAScreenKnownToShowIt() throws {
        var facts = try film()
        facts.sourceVideo = try stream(#"{"Type":"Video","Width":3840,"Height":2160,"VideoRangeType":"HDR10Plus"}"#)
        XCTAssertEqual(line(facts), "4K · HDR10 · Atmos")
        facts.display.insert(.hdr10Plus)
        XCTAssertEqual(line(facts), "4K · HDR10+ · Atmos")
    }

    func testAConvertedStreamShowsTheConvertedValues() throws {
        var facts = try film()
        facts.video = .converted
        facts.audio = .converted
        (facts.outputWidth, facts.outputHeight, facts.outputChannels) = (1920, 800, 2)
        XCTAssertEqual(PlayingBadges.make(for: facts), PlayingBadges(resolution: "1080p", sound: .channels(2)))
        // Still HDR after the conversion: only the player can tell.
        facts.player.ranges = [.hdr10]
        XCTAssertEqual(PlayingBadges.make(for: facts).range, .hdr10)
    }

    func testNothingIsGuessedWhenTheServerHasNotSaid() throws {
        var facts = try film()
        facts.video = .unknown
        facts.audio = .unknown
        XCTAssertNil(line(facts))
    }

    func testThePlayersWordBeatsTheServers() throws {
        var facts = try film()
        facts.player = PlayerReading(width: 1280, height: 720, ranges: [], audioCodec: "mp4a", channels: 2)
        XCTAssertEqual(PlayingBadges.make(for: facts), PlayingBadges(resolution: "720p", sound: .channels(2)))
    }

    func testResolutionNames() {
        func name(_ width: Int, _ height: Int) -> String? { PlayingBadges.resolutionName(width: width, height: height) }
        XCTAssertEqual(name(3840, 1600), "4K")
        XCTAssertEqual(name(2560, 1440), "1440p")
        XCTAssertEqual(name(1920, 800), "1080p")
        XCTAssertEqual(name(1440, 1080), "1080p")
        XCTAssertEqual(name(1080, 1920), "1080p", "portrait")
        XCTAssertEqual(name(1280, 536), "720p")
        XCTAssertEqual(name(720, 576), "576p")
        XCTAssertNil(name(0, 0))
    }

    // MARK: Sound

    func testAtmosOnlyWhenTheAtmosTrackArrives() throws {
        var facts = try film()
        facts.audio = .converted
        facts.outputChannels = 6
        XCTAssertEqual(PlayingBadges.make(for: facts).sound, .channels(6))
        facts.audio = .untouched
        facts.player.audioCodec = "mp4a"
        XCTAssertEqual(PlayingBadges.make(for: facts).sound, .channels(6))
        facts.player.audioCodec = "ec-3"
        XCTAssertEqual(PlayingBadges.make(for: facts).sound, .atmos)
    }

    func testMPVShowsWhatItPutsOut() throws {
        var facts = try film()
        facts.engine = .mpv
        XCTAssertEqual(line(facts), "4K", "nothing about range or sound until mpv says")
        facts.player.ranges = [.hdr10]
        facts.player.channels = 2
        XCTAssertEqual(PlayingBadges.make(for: facts), PlayingBadges(resolution: "4K", range: .hdr10, sound: .channels(2)))
        facts.player.ranges = []
        XCTAssertNil(PlayingBadges.make(for: facts).range, "tone-mapped to SDR")
    }

    // MARK: Text

    func testSpeedShowsOnlyWhenItIsNotNormal() {
        XCTAssertNil(line(PlayingFacts()))
        XCTAssertEqual(line(PlayingFacts(speed: 1.5)), "1.5×")
        XCTAssertEqual(line(PlayingFacts(speed: 0.75)), "0.75×")
        XCTAssertEqual(line(PlayingFacts(speed: 2)), "2×")
    }

    func testTheSoundGoesFirstThenTheRange() {
        let badges = PlayingBadges(resolution: "4K", range: .hdr10, sound: .channels(8), speed: 1.25)
        XCTAssertEqual(PlayingBadges.Detail.allCases.map(badges.text), ["4K · HDR10 · 7.1 · 1.25×", "4K · HDR10 · 1.25×", "4K · 1.25×"])
    }

    func testItIsSpokenInWords() {
        XCTAssertEqual(
            PlayingBadges(resolution: "4K", range: .dolbyVision, sound: .atmos, speed: 1.5).spoken,
            "4K, Dolby Vision, Dolby Atmos, Speed \(1.5.formatted())"
        )
        XCTAssertEqual(PlayingBadges(resolution: "1080p", sound: .channels(6)).spoken, "1080p, 5.1 surround sound")
    }

    // MARK: Reading AVPlayer's tracks

    private func video(_ type: CMVideoCodecType, transfer: CFString?, atoms: [String: Data] = [:]) throws -> PlayerReading {
        var extensions: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms]
        extensions[kCMFormatDescriptionExtension_TransferFunction] = transfer
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: type, width: 3840, height: 2160,
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        var reading = PlayerReading()
        reading.readVideo(try XCTUnwrap(format))
        return reading
    }

    func testTheRangeIsReadOffTheTrack() throws {
        let pq = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        XCTAssertEqual(try video(kCMVideoCodecType_HEVC, transfer: pq).ranges, [.hdr10])
        XCTAssertEqual(try video(kCMVideoCodecType_HEVC, transfer: pq, atoms: ["dvvC": Data([1])]).ranges, [.dolbyVision, .hdr10])
        XCTAssertEqual(try video(kCMVideoCodecType_DolbyVisionHEVC, transfer: nil).ranges, [.dolbyVision])
        XCTAssertEqual(try video(kCMVideoCodecType_HEVC, transfer: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG).ranges, [.hlg])
        XCTAssertEqual(try video(kCMVideoCodecType_H264, transfer: kCMFormatDescriptionTransferFunction_ITU_R_709_2).ranges, [])
        XCTAssertNil(try video(kCMVideoCodecType_HEVC, transfer: nil).ranges, "untagged: not known to be SDR")
        XCTAssertEqual(try video(kCMVideoCodecType_HEVC, transfer: pq).width, 3840)
    }

    /// The box as ffmpeg writes it for a plain 5.1 track, then the same with
    /// the object audio flag and its complexity.
    func testAtmosIsReadOffTheTracksOwnBox() {
        let name = Data("dec3".utf8)
        let plain: [UInt8] = [0x0c, 0x00, 0x20, 0x0f, 0x00]
        XCTAssertFalse(PlayerReading.carriesAtmos(cookie: Data([0, 0, 0, 13]) + name + Data(plain)))
        XCTAssertTrue(PlayerReading.carriesAtmos(cookie: Data([0, 0, 0, 15]) + name + Data(plain + [0x01, 0x10])))
        // A dependent substream (7.1) takes one byte more.
        XCTAssertTrue(PlayerReading.carriesAtmos(cookie: name + Data([0x0c, 0x00, 0x20, 0x0f, 0x02, 0x00, 0x01, 0x10])))
        XCTAssertFalse(PlayerReading.carriesAtmos(cookie: name + Data([0x0c])))
        XCTAssertFalse(PlayerReading.carriesAtmos(cookie: Data(plain)))
    }

    // MARK: The player's own state

    func testNothingIsShownBetweenTwoStreams() throws {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        viewModel.playingStream.tracks = PlayerReading(width: 3840, height: 2160, ranges: [.hdr10], channels: 6)
        viewModel.playingStream.display = [.hdr10]
        XCTAssertNil(viewModel.playingBadges.text(), "no player")
        viewModel.player = AVPlayer()
        XCTAssertEqual(viewModel.playingBadges.text(), "4K · HDR10 · 5.1")
        viewModel.clearPlayingStream()
        XCTAssertNil(viewModel.playingBadges.text(), "the next one hasn't said anything yet")
    }
}
