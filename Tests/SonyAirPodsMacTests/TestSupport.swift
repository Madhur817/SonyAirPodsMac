//
//  TestSupport.swift
//  SonyAirPodsMacTests
//
//  A manual timer scheduler and a simulated Sony headset that speaks the MDR
//  protocol, so connection logic can be tested without Bluetooth hardware.
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import SonyAirPodsMac
#endif

// MARK: - Manual scheduler

final class ManualScheduler: MDRScheduler {
    final class Token: MDRCancellable {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    private(set) var pending: [(Token, () -> Void)] = []

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> MDRCancellable {
        let token = Token()
        pending.append((token, block))
        return token
    }

    /// Fires every timer that is still active (as if all their delays elapsed).
    func fireAll() {
        let timers = pending
        pending.removeAll()
        for (token, block) in timers where !token.cancelled { block() }
    }

    var activeCount: Int { pending.filter { !$0.0.cancelled }.count }
}

// MARK: - Simulated headset

/// Behaves like a Sony headset on the far end of the RFCOMM channel:
/// ACKs every command, answers the queries its model supports, applies ANC
/// changes only when they use its own payload layout, and can close the
/// channel like Sony does when idle.
///
/// Replies are queued and delivered by `run()`, like real asynchronous
/// Bluetooth callbacks.
final class FakeSonyHeadset: SonyTransport {

    struct Model {
        var version: SonyProtocolVersion = .v2
        var isEarbuds = false
        var ancLayout: SonyANCLayout = .v2(subcode: 0x15, hasWindByte: false)
        /// v2 L/R battery request code this model answers (0x09 or 0x01).
        var dualBatteryCode: UInt8 = 0x09
        var answersInit = true
        var answersANCQuery = true
        /// DSEE / Speak-to-Chat / EQ queries.
        var answersFeatureQueries = true
    }

    var model: Model
    weak var session: SonyDeviceSession?

    // Headset-side state
    var soundMode: SoundMode = .noiseCancelling
    var focusOnVoice = false
    var ambientLevel = 10
    var single = BatteryReading(level: 60, isCharging: false)
    var left = BatteryReading(level: 80, isCharging: false)
    var right = BatteryReading(level: 70, isCharging: false)
    var chargingCase = BatteryReading(level: 50, isCharging: true)

    // Observations
    private(set) var isOpen = false
    private(set) var openCount = 0
    private(set) var commands: [[UInt8]] = []
    private(set) var rejectedANCSets: [[UInt8]] = []

    private var openRequested = false
    private var parser = MDRStreamParser()
    private var outbox: [[UInt8]] = []
    private var sequence: UInt8 = 0

    init(model: Model) {
        self.model = model
    }

    var ancSets: [[UInt8]] { commands.filter { $0.first == MDRPayload.ancSet } }

    // MARK: SonyTransport

    func write(_ bytes: [UInt8]) -> Bool {
        guard isOpen else { return false }
        for result in parser.feed(bytes) {
            guard case .success(let frame) = result else {
                XCTFail("headset received a malformed frame: \(result)")
                continue
            }
            handle(frame)
        }
        return true
    }

    func openChannel() {
        openRequested = true
    }

    // MARK: Test controls

    /// Delivers queued events (channel open, ACKs, replies) until quiet.
    func run(file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<10_000 {
            if openRequested {
                openRequested = false
                isOpen = true
                openCount += 1
                sequence = 0
                parser.reset()
                session?.transportDidOpen()
                continue
            }
            guard !outbox.isEmpty else { return }
            session?.receive(outbox.removeFirst())
        }
        XCTFail("headset conversation did not settle", file: file, line: line)
    }

    /// Closes the control channel like Sony does after idling.
    func closeChannel() {
        isOpen = false
        outbox.removeAll()
        parser.reset()
        session?.transportDidClose()
    }

    // MARK: Protocol

    private func handle(_ frame: MDRFrame) {
        guard frame.type != .ack else { return }
        commands.append(frame.payload)
        outbox.append(MDRCodec.encode(SonyProtocolEngine.ackFrame(forReceivedSequence: frame.sequence)))
        for reply in replies(to: frame.payload) {
            outbox.append(MDRCodec.encode(MDRFrame(type: .command1, sequence: sequence, payload: reply)))
            sequence ^= 1
        }
    }

    private func replies(to p: [UInt8]) -> [[UInt8]] {
        guard let code = p.first, p.count >= 2 else { return [] }
        let v1 = model.version == .v1

        switch code {
        case MDRPayload.initRequest:
            guard model.answersInit else { return [] }
            return v1 ? [[0x01, 0x00, 0x40, 0x10]] : [[0x01, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00]]

        case MDRPayload.batteryRequestV1 where v1, MDRPayload.batteryRequestV2 where !v1:
            let reply = v1 ? MDRPayload.batteryReplyV1 : MDRPayload.batteryReplyV2
            let type = p[1]
            let dualCode: UInt8 = v1 ? 0x01 : model.dualBatteryCode
            let caseCode: UInt8 = v1 ? 0x02 : 0x0A
            if type == 0x00, !model.isEarbuds {
                return [[reply, 0x00, UInt8(single.level), single.isCharging ? 1 : 0]]
            }
            if type == dualCode, model.isEarbuds {
                return [[reply, type, UInt8(left.level), left.isCharging ? 1 : 0,
                         UInt8(right.level), right.isCharging ? 1 : 0]]
            }
            if type == caseCode, model.isEarbuds {
                return [[reply, type, UInt8(chargingCase.level), chargingCase.isCharging ? 1 : 0]]
            }
            return []

        case MDRPayload.ancGet:
            guard model.answersANCQuery else { return [] }
            switch model.ancLayout {
            case .v1: return p[1] == 0x02 ? [ancState(MDRPayload.ancReply)] : []
            case .v2(let subcode, _): return p[1] == subcode ? [ancState(MDRPayload.ancReply)] : []
            case .v2AmbientOnly(let subcode): return p[1] == subcode ? [ancState(MDRPayload.ancReply)] : []
            }

        case MDRPayload.ancSet:
            var asNotify = p
            asNotify[0] = MDRPayload.ancNotify
            guard case let .soundMode(mode, voice, level, layout)? =
                    SonyPayloadDecoder.decode(asNotify, version: model.version),
                  layout == model.ancLayout else {
                rejectedANCSets.append(p)
                return []
            }
            soundMode = mode
            focusOnVoice = voice
            if mode == .ambientSound { ambientLevel = level }
            return [ancState(MDRPayload.ancNotify)]

        case MDRPayload.upscalingGet:
            guard model.answersFeatureQueries else { return [] }
            return [v1 ? [MDRPayload.upscalingReply, 0x02, 0x00, 0x00] : [MDRPayload.upscalingReply, 0x01, 0x00]]
        case MDRPayload.systemGet:
            guard model.answersFeatureQueries else { return [] }
            return [v1 ? [MDRPayload.systemReply, 0x05, 0x01, 0x00] : [MDRPayload.systemReply, 0x0C, 0x01, 0x01]]
        case MDRPayload.equalizerGet:
            guard model.answersFeatureQueries else { return [] }
            return [[MDRPayload.equalizerReply, v1 ? 0x01 : 0x00, 0x00, 0x00]]
        default:
            return []
        }
    }

    /// Current ANC state in this model's layout.
    private func ancState(_ code: UInt8) -> [UInt8] {
        var bytes = SonyCommand.setSoundMode(soundMode, focusOnVoice: focusOnVoice,
                                             ambientLevel: ambientLevel, layout: model.ancLayout)
        bytes[0] = code
        if case .v1 = model.ancLayout { bytes[2] = soundMode == .off ? 0x00 : 0x01 }
        return bytes
    }
}
