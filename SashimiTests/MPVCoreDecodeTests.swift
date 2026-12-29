import XCTest
@testable import Sashimi
#if canImport(Libmpv)
import Libmpv
#endif

/// The libmpv C-struct mapping: every payload must be read as the type its
/// `format` says, never reinterpreted (a DOUBLE read as `char *` crashes).
final class MPVCoreDecodeTests: XCTestCase {
    #if canImport(Libmpv)
    private func decode<T>(_ name: String, _ format: mpv_format, _ value: T) -> MPVEvent? {
        var payload = value
        return name.withCString { cName in
            withUnsafeMutableBytes(of: &payload) { bytes in
                MPVCore.decode(mpv_event_property(name: cName, format: format, data: bytes.baseAddress))
            }
        }
    }

    private func decodeString(_ name: String, _ value: String) -> MPVEvent? {
        value.withCString { cValue in
            decode(name, MPV_FORMAT_STRING, Optional(cValue))
        }
    }

    private func decodeNone(_ name: String) -> MPVEvent? {
        name.withCString { MPVCore.decode(mpv_event_property(name: $0, format: MPV_FORMAT_NONE, data: nil)) }
    }

    func testDoublePayloads() {
        XCTAssertEqual(decode("time-pos", MPV_FORMAT_DOUBLE, 12.5), .timePos(12.5))
        XCTAssertEqual(decode("duration", MPV_FORMAT_DOUBLE, 2400.0), .duration(2400))
        XCTAssertEqual(decode("container-fps", MPV_FORMAT_DOUBLE, 23.976), .fps(23.976))
    }

    func testFlagPayloadsAreFourByteInts() {
        XCTAssertEqual(decode("pause", MPV_FORMAT_FLAG, Int32(1)), .pause(true))
        XCTAssertEqual(decode("seeking", MPV_FORMAT_FLAG, Int32(0)), .seeking(false))
        XCTAssertEqual(decode("paused-for-cache", MPV_FORMAT_FLAG, Int32(1)), .pausedForCache(true))
        XCTAssertEqual(decode("eof-reached", MPV_FORMAT_FLAG, Int32(1)), .eofReached(true))
    }

    func testInt64Payload() {
        XCTAssertEqual(decode("frame-drop-count", MPV_FORMAT_INT64, Int64(42)), .frameDropCount(42))
    }

    func testStringPayloads() {
        XCTAssertEqual(decodeString("aid", "2"), .aid(2))
        XCTAssertEqual(decodeString("sid", "no"), .sid(nil))
        XCTAssertEqual(decodeString("hwdec-current", "videotoolbox"), .hwdecCurrent("videotoolbox"))
        XCTAssertEqual(decodeString("track-list", "[]"), .trackList("[]"))
    }

    func testAudioLayoutsBeforeAndAfterTheDownmix() {
        let source = #"{"samplerate":48000,"channel-count":6,"channels":"5.1(side)","hr-channels":"5.1(side)","format":"floatp"}"#
        let output = #"{"samplerate":48000,"channel-count":2,"channels":"stereo","hr-channels":"stereo","format":"floatp"}"#
        XCTAssertEqual(decodeString("audio-params", source), .audioInput(EngineAudioLayout(channels: 6, name: "5.1(side)")))
        XCTAssertEqual(decodeString("audio-out-params", output), .audioOutput(EngineAudioLayout(channels: 2, name: "stereo")))
        XCTAssertEqual(decodeNone("audio-out-params"), .audioOutput(nil))
        let state = MPVStateReducer.reduce(PlaybackEngineState(), .audioInput(EngineAudioLayout(channels: 6, name: "5.1(side)")))
        XCTAssertEqual(state.audioInput?.channels, 6)
    }

    /// The picture after mpv's own tone mapping (#1242).
    func testTheTransferMPVPutsOut() {
        XCTAssertEqual(decodeString("video-target-params", #"{"w":3840,"h":2160,"gamma":"pq"}"#), .videoOutput(transfer: "pq"))
        XCTAssertEqual(decodeNone("video-target-params"), .videoOutput(transfer: nil))
        let state = MPVStateReducer.reduce(PlaybackEngineState(), .videoOutput(transfer: "hlg"))
        XCTAssertEqual(state.outputTransfer, "hlg")
    }

    func testNonePayloadsMapToUnknown() {
        XCTAssertEqual(decodeNone("time-pos"), .timePos(nil))
        XCTAssertEqual(decodeNone("duration"), .duration(nil))
        XCTAssertEqual(decodeNone("hwdec-current"), .hwdecCurrent(nil))
        XCTAssertEqual(decodeNone("aid"), .aid(nil))
        XCTAssertNil(decodeNone("video-params"))
    }

    func testMismatchedFormatIsNotReinterpreted() {
        // A DOUBLE payload on a string property must not be read as a pointer.
        XCTAssertEqual(decode("hwdec-current", MPV_FORMAT_DOUBLE, 12.5), .hwdecCurrent(nil))
        XCTAssertEqual(decode("time-pos", MPV_FORMAT_FLAG, Int32(1)), .timePos(nil))
    }

    func testEndFileReasons() {
        XCTAssertEqual(MPVCore.endFileEvent(reason: MPV_END_FILE_REASON_EOF, error: 0), .endFile(error: nil))
        XCTAssertEqual(MPVCore.endFileEvent(reason: MPV_END_FILE_REASON_STOP, error: 0), .endFile(error: nil))
        XCTAssertNil(MPVCore.endFileEvent(reason: MPV_END_FILE_REASON_QUIT, error: 0))
        XCTAssertNil(MPVCore.endFileEvent(reason: MPV_END_FILE_REASON_REDIRECT, error: 0))
        let failed = MPVCore.endFileEvent(reason: MPV_END_FILE_REASON_ERROR,
                                          error: MPV_ERROR_LOADING_FAILED.rawValue)
        guard case .endFile(let message)? = failed else { return XCTFail("expected endFile, got \(String(describing: failed))") }
        XCTAssertEqual(message, "loading failed")
    }

    func testVideoParamsFromJSON() {
        let json = #"{"w":3840,"h":2160,"gamma":"pq","primaries":"bt.2020","pixelformat":"p010"}"#
        XCTAssertEqual(MPVCore.videoParams(fromJSON: json),
                       .videoParams(width: 3840, height: 2160, gamma: "pq", primaries: "bt.2020"))
        XCTAssertEqual(MPVCore.videoParams(fromJSON: #"{"w":1920,"h":1080}"#),
                       .videoParams(width: 1920, height: 1080, gamma: nil, primaries: nil))
        XCTAssertNil(MPVCore.videoParams(fromJSON: #"{"h":1080}"#))
        XCTAssertNil(MPVCore.videoParams(fromJSON: "not json"))
        XCTAssertNil(MPVCore.videoParams(fromJSON: nil))
    }
    #else
    func testLibmpvIsImportableInTests() {
        XCTFail("Libmpv is not importable from SashimiTests; the decode tests did not run")
    }
    #endif
}
