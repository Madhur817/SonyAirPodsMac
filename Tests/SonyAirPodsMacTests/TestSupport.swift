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
        /// Byte for "sound mode" in button assignments (0x00 or 0x35);
        /// assignments using the other one are rejected.
        var buttonAmbientCode: UInt8 = 0x00
        var hasButtonFunctions = false
        var hasAmbientButtonCycle = false
        var ambientButtonVariant: UInt8 = 0x35
        var hasTouchSensor = false
        /// nil = no multipoint.
        var pairedListKind: PairedDeviceListKind?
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
    var buttons = ButtonAssignment(left: .ambientSoundControl, right: .playback)
    var ambientButtonCycle: AmbientButtonCycle = .noiseCancellingAmbientOff
    var touchSensor = true
    var pairedDevices: [PairedDevice] = []
    /// Make the next peripheral request fail with this result byte.
    var nextPeripheralResult: UInt8?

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
        if frame.type == .command2 { table2Commands.append(frame.payload) }
        outbox.append(MDRCodec.encode(SonyProtocolEngine.ackFrame(forReceivedSequence: frame.sequence)))
        let answers: [(MDRDataType, [UInt8])] = frame.type == .command2
            ? table2Replies(to: frame.payload).map { (.command2, $0) }
            : replies(to: frame.payload).map { (.command1, $0) }
        for (type, reply) in answers {
            outbox.append(MDRCodec.encode(MDRFrame(type: type, sequence: sequence, payload: reply)))
            sequence ^= 1
        }
    }

    private(set) var table2Commands: [[UInt8]] = []

    // MARK: Command table 2 (multipoint)

    private func table2Replies(to p: [UInt8]) -> [[UInt8]] {
        guard let kind = model.pairedListKind, p.count >= 2 else { return [] }
        switch p[0] {
        case MDRPayload.peripheralGetParam:
            return p[1] == kind.rawValue ? [deviceList(MDRPayload.peripheralReplyParam)] : []

        case MDRPayload.peripheralSetExtendedParam where p[1] == MDRPayload.peripheralSourceSwitch:
            guard p.count == 19 else { return [] }
            let address = String(decoding: p[2...], as: UTF8.self)
            var result: UInt8 = 0x00
            if let forced = nextPeripheralResult {
                result = forced
                nextPeripheralResult = nil
            } else if let i = pairedDevices.firstIndex(where: { $0.address == address && $0.isConnected }) {
                for j in pairedDevices.indices { pairedDevices[j].isPlaying = j == i }
            } else {
                result = 0x03 // A2DP not connected
            }
            return [[MDRPayload.peripheralNotifyExtendedParam, 0x01, result] + Array(p[2...])]

        case MDRPayload.peripheralSetExtendedParam where p[1] == kind.rawValue:
            guard p.count == 20, let action = PeripheralAction(rawValue: p[2]) else { return [] }
            let address = String(decoding: p[3...], as: UTF8.self)
            guard let i = pairedDevices.firstIndex(where: { $0.address == address }) else { return [] }
            var result = action.rawValue << 4
            if let forced = nextPeripheralResult {
                result = forced
                nextPeripheralResult = nil
            } else {
                switch action {
                case .connect: pairedDevices[i].isConnected = true
                case .disconnect:
                    pairedDevices[i].isConnected = false
                    pairedDevices[i].isPlaying = false
                case .unpair: pairedDevices.remove(at: i)
                }
            }
            return [[MDRPayload.peripheralNotifyExtendedParam, kind.rawValue, action.rawValue, result] + Array(p[3...]),
                    deviceList(MDRPayload.peripheralNotifyParam)]
        default:
            return []
        }
    }

    private func deviceList(_ code: UInt8) -> [UInt8] {
        guard let kind = model.pairedListKind else { return [] }
        var bytes: [UInt8] = [code, kind.rawValue, UInt8(pairedDevices.count)]
        var playback: UInt8 = 0
        for (i, device) in pairedDevices.enumerated() {
            // connectedStatus: 0 = not connected, otherwise a link id.
            let status: UInt8 = device.isConnected ? UInt8(i + 1) : 0
            if device.isPlaying { playback = status }
            bytes += Array(device.address.utf8) + [status]
            if kind == .withClassOfDevice { bytes += [0x5A, 0x02, 0x0C] }
            let name = Array(device.name.utf8)
            bytes += [UInt8(name.count)] + name
        }
        return bytes + [playback]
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
        case MDRPayload.systemGet where p[1] == (v1 ? 0x06 : 0x03):
            guard model.hasButtonFunctions else { return [] }
            return [buttonState(MDRPayload.systemReply)]
        case MDRPayload.systemSet where p[1] == (v1 ? 0x06 : 0x03):
            guard model.hasButtonFunctions, p.count == 5,
                  [p[3], p[4]].allSatisfy({ $0 != (model.buttonAmbientCode == 0x00 ? 0x35 : 0x00) }),
                  let l = EarbudButtonFunction(code: p[3]), let r = EarbudButtonFunction(code: p[4]) else { return [] }
            buttons = ButtonAssignment(left: l, right: r)
            return [buttonState(MDRPayload.systemNotify)]
        case MDRPayload.systemGet:
            guard model.answersFeatureQueries else { return [] }
            return [v1 ? [MDRPayload.systemReply, 0x05, 0x01, 0x00] : [MDRPayload.systemReply, 0x0C, 0x01, 0x01]]
        case MDRPayload.ambientButtonGet where !v1:
            guard model.hasAmbientButtonCycle, p[1] == 0x03 else { return [] }
            return [ambientButtonState(MDRPayload.ambientButtonReply)]
        case MDRPayload.ambientButtonSet where !v1:
            guard model.hasAmbientButtonCycle, p.count == 7, p[3] == model.ambientButtonVariant,
                  let cycle = AmbientButtonCycle(rawValue: p[6]) else { return [] }
            ambientButtonCycle = cycle
            return [ambientButtonState(MDRPayload.ambientButtonNotify)]
        case MDRPayload.generalSettingGet where v1:
            guard model.hasTouchSensor, p[1] == 0xD2 else { return [] }
            return [[MDRPayload.generalSettingReply, 0xD2, 0x01, touchSensor ? 1 : 0]]
        case MDRPayload.generalSettingSet where v1:
            guard model.hasTouchSensor, p.count == 4, p[1] == 0xD2 else { return [] }
            touchSensor = p[3] == 0x01
            return [[MDRPayload.generalSettingNotify, 0xD2, 0x01, touchSensor ? 1 : 0]]
        case MDRPayload.equalizerGet:
            guard model.answersFeatureQueries else { return [] }
            return [[MDRPayload.equalizerReply, v1 ? 0x01 : 0x00, 0x00, 0x00]]
        default:
            return []
        }
    }

    private func buttonState(_ code: UInt8) -> [UInt8] {
        let sub: UInt8 = model.version == .v1 ? 0x06 : 0x03
        return [code, sub, 0x02, buttons.left.code(ambientCode: model.buttonAmbientCode),
                buttons.right.code(ambientCode: model.buttonAmbientCode)]
    }

    private func ambientButtonState(_ code: UInt8) -> [UInt8] {
        [code, 0x03, 0x01, model.ambientButtonVariant, 0x01, 0x00, ambientButtonCycle.rawValue]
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
