//
//  TestSupport.swift
//  OpenSoundLinkTests
//
//  A manual timer scheduler and a simulated Sony headset that speaks the MDR
//  protocol, so connection logic can be tested without Bluetooth hardware.
//

import XCTest
#if canImport(HeadsetCore)
@testable import HeadsetCore
#else
@testable import OpenSoundLink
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

        /// Answer `06 00` with a function list derived from this model.
        var answersFunctionList = true
        var extraFunctions: [UInt8] = []
        /// 5 bands + Clear Bass (EQ type 00 on v2, 01 on v1).
        var hasEqualizerBands = false
        var hasConnectionPriority = false
        var hasAutoPowerOff = false
        var hasAutoPause = false
        var hasVoiceGuidance = false
        var hasPowerOff = false
        /// Headset-described switches (slot → key).
        var generalSettings: [UInt8: String] = [:]
        var modelName = "Fake Headset"
        var firmware = "1.2.3"
        /// v1 NC Optimizer (function 0x81).
        var hasNCOptimizer = false
        /// Play status, media keys and volume (v1 0xA1, v2 0xA1).
        var hasPlayback = false
        /// v2 Background Music inquired type (0x03 or 0x09), nil = none.
        var backgroundMusicType: UInt8?
        var hasCinema = false
        /// v2 T2 Safe Listening function (0x50…0x53), nil = none.
        var safeListeningFunction: UInt8?
        /// v2 T2 wearing status checker (0xF0).
        var hasWearingStatus = false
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
    var eqPreset: UInt8 = 0x00
    var eqSteps: [UInt8] = [10, 10, 10, 10, 10, 10]
    var dsee = false
    var speakToChat = false
    var connectionPriority: UInt8 = 0x00
    var stcSensitivity: UInt8 = 0x00
    var stcTimeout: UInt8 = 0x01
    var autoPowerOff: UInt8 = 0x01
    var autoPause = true
    var voiceGuidance = true
    var voiceGuidanceVolume: Int8 = 0
    var generalSettingValues: [UInt8: Bool] = [:]
    var pairingMode = false
    private(set) var poweredOff = false
    var adaptiveAmbient = false
    var adaptiveSensitivity: AdaptiveSensitivity = .standard
    var optimizerPhase: NCOptimizerPhase = .idle
    var optimizerPressure: UInt8 = 0x08
    var playback: PlaybackState = .paused
    var volume: UInt8 = 12
    var backgroundMusicOn = false
    var backgroundMusicRoom: BGMRoomSize = .middle
    var cinemaOn = false
    /// Whether each listening mode may be switched on now.
    var backgroundMusicAvailable = true
    var cinemaAvailable = true
    var soundPressure: UInt8 = 0xFF
    var wearing: WearingStatus = .worn
    /// Listening-mode status queries the headset ignores.
    var answersListeningStatus = true

    /// The function list this model reports in its `07` reply.
    var functionList: [UInt8] {
        let v1 = model.version == .v1
        var f: [UInt8] = []
        if v1 {
            f += model.isEarbuds ? [0x15, 0x18] : [0x11]
            f.append(0x62)
            if model.answersFeatureQueries { f += [0xE2, 0xF5, 0x51] }
            if model.hasButtonFunctions { f.append(0xF6) }
            if model.hasTouchSensor { f.append(0xD2) }
            if model.pairedListKind != nil { f.append(0x38) }
            if model.hasVoiceGuidance { f.append(0x39) }
            if model.hasAutoPowerOff { f.append(0xF4) }
            if model.hasAutoPause { f.append(0xF3) }
            if model.hasPowerOff { f.append(0x21) }
            if model.hasNCOptimizer { f.append(0x81) }
            if model.hasPlayback { f.append(0xA1) }
        } else {
            if model.isEarbuds {
                f.append(model.dualBatteryCode == 0x01 ? 0x21 : 0x29)
                f.append(0x2A)
            } else {
                f.append(0x20)
            }
            switch model.ancLayout {
            case .v2AmbientOnly: f.append(0x67)
            case .v2NoiseAdaptive: f.append(0x6D)
            default: f.append(0x6B)
            }
            if model.answersFeatureQueries { f += [0xE2, 0xFC, 0x50] }
            if model.hasButtonFunctions { f.append(0xF3) }
            if model.hasAutoPowerOff { f.append(0x24) }
            if model.hasAutoPause { f.append(0xF1) }
            if model.hasPowerOff { f.append(0x23) }
            if model.hasPlayback { f.append(0xA1) }
            if model.backgroundMusicType != nil || model.hasCinema { f.append(0xE6) }
            if let type = model.backgroundMusicType { f.append(type == 0x09 ? 0xEB : 0xE4) }
            if model.hasCinema { f.append(0xE5) }
        }
        if model.hasConnectionPriority { f.append(0xE1) }
        f += model.generalSettings.keys.sorted()
        return f + model.extraFunctions
    }

    var functionListTable2: [UInt8] {
        var f: [UInt8] = []
        switch model.pairedListKind {
        case .classic?: f += [0x30, 0x31]
        case .withClassOfDevice?: f += [0x32, 0x31]
        default: break
        }
        if model.hasVoiceGuidance { f += [0x40, 0x42] }
        if let safe = model.safeListeningFunction { f.append(safe) }
        if model.hasWearingStatus { f.append(0xF0) }
        return f
    }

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
        guard p.count >= 2 else { return [] }
        let v1 = model.version == .v1
        switch p[0] {
        case 0x06 where !v1:
            guard model.answersFunctionList else { return [] }
            let list = functionListTable2
            return [[0x07, 0x00, UInt8(list.count)] + list.flatMap { [$0, 0x00] }]
        case 0x46 where model.hasVoiceGuidance:
            if p[1] == 0x20 { return [[0x47, 0x20, UInt8(bitPattern: voiceGuidanceVolume)]] }
            return v1 ? [[0x47, 0x01, 0x01, voiceGuidance ? 1 : 0]] : [[0x47, 0x01, voiceGuidance ? 0 : 1]]
        case 0x5A where !v1 && model.safeListeningFunction != nil:
            guard let safe = model.safeListeningFunction, p[1] == safe - 0x50 else { return [] }
            return [[0x5B, p[1], soundPressure, 0x00]]
        case 0xF2 where !v1 && model.hasWearingStatus && p[1] == 0x00:
            return [[0xF3, 0x00, wearing.rawValue]]
        case 0x48 where model.hasVoiceGuidance:
            if p[1] == 0x20, p.count >= 3 {
                voiceGuidanceVolume = Int8(bitPattern: p[2])
                return [[0x49, 0x20, p[2]]]
            }
            voiceGuidance = v1 ? p.last == 0x01 : p.last == 0x00
            return v1 ? [[0x49, 0x01, 0x01, voiceGuidance ? 1 : 0]] : [[0x49, 0x01, voiceGuidance ? 0 : 1]]
        default:
            break
        }
        guard let kind = model.pairedListKind else { return [] }
        switch p[0] {
        case 0x32 where p[1] == kind.rawValue:
            return [[0x33, kind.rawValue, pairingMode ? 1 : 0]]
        case 0x34 where p[1] == kind.rawValue && p.count >= 3:
            pairingMode = p[2] == 0x01
            return [[0x35, kind.rawValue, pairingMode ? 1 : 0]]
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

        case MDRPayload.optimizerGetStatus where v1 && model.hasNCOptimizer && p[1] == 0x01:
            return [[MDRPayload.optimizerRetStatus, 0x01, 0x00, optimizerPhase.rawValue]]
        case MDRPayload.optimizerGetParam where v1 && model.hasNCOptimizer && p[1] == 0x01:
            return [optimizerResult(MDRPayload.optimizerRetParam)]
        case MDRPayload.optimizerSetStatus where v1 && model.hasNCOptimizer && p.count == 4:
            // A real headset steps through the phases over ~30 s.
            optimizerPhase = p[3] == 0x01 ? .finished : .idle
            if p[3] == 0x01 { optimizerPressure = 0x09 }
            return p[3] == 0x01
                ? [[MDRPayload.optimizerNotifyStatus, 0x01, 0x00, NCOptimizerPhase.measuringWearing.rawValue],
                   [MDRPayload.optimizerNotifyStatus, 0x01, 0x00, NCOptimizerPhase.finished.rawValue]]
                : [[MDRPayload.optimizerNotifyStatus, 0x01, 0x00, NCOptimizerPhase.idle.rawValue]]

        case MDRPayload.playGetStatus where model.hasPlayback && p[1] == 0x01:
            return [playbackState(MDRPayload.playRetStatus)]
        case MDRPayload.playSetStatus where model.hasPlayback && p.count == 4:
            switch p[3] {
            case 0x07: playback = .playing
            case 0x01: playback = .paused
            default: return []
            }
            return [playbackState(MDRPayload.playNotifyStatus)]
        case MDRPayload.playGetParam where model.hasPlayback:
            guard p == (v1 ? [0xA6, 0x01, 0x20] : [0xA6, 0x20]) else { return [] }
            return [volumeState(MDRPayload.playRetParam)]
        case MDRPayload.playSetParam where model.hasPlayback:
            guard p.count == (v1 ? 4 : 3), p[v1 ? 2 : 1] == 0x20 else { return [] }
            volume = p.last ?? volume
            return [volumeState(MDRPayload.playNotifyParam)]

        case MDRPayload.audioGetStatus where !v1:
            guard answersListeningStatus, let available = listeningAvailable(type: p[1]) else { return [] }
            return [[MDRPayload.audioRetStatus, p[1], available ? 0x00 : 0x01] + (p[1] == 0x09 ? [0x00] : [])]
        case MDRPayload.upscalingGet where !v1 && listeningAvailable(type: p[1]) != nil:
            return [listeningState(MDRPayload.upscalingReply, type: p[1])]
        case MDRPayload.upscalingSet where !v1 && listeningAvailable(type: p[1]) != nil:
            let on = p[2] == 0x00
            if p[1] == 0x04 {
                guard p.count == 3 else { return [] }
                if on && !cinemaAvailable { return [] }
                cinemaOn = on
            } else {
                guard p.count == 4, let room = BGMRoomSize(rawValue: p[3]) else { return [] }
                if on && !backgroundMusicAvailable { return [] }
                backgroundMusicOn = on
                backgroundMusicRoom = room
            }
            return [listeningState(MDRPayload.upscalingNotify, type: p[1])]

        case 0x06:
            guard model.answersFunctionList else { return [] }
            let list = functionList
            return [[0x07, 0x00, UInt8(list.count)] + (v1 ? list : list.flatMap { [$0, 0x00] })]
        case 0x04:
            guard model.answersFunctionList else { return [] }
            let text = Array((p[1] == 0x01 ? model.modelName : model.firmware).utf8)
            return [[0x05, p[1], UInt8(text.count)] + text]
        case 0x50:
            guard model.hasEqualizerBands, p[1] == (v1 ? 0x01 : 0x00) else { return [] }
            var reply: [UInt8] = [0x51, p[1], 0x06, 21, 0x02]
            for (id, name) in [(UInt8(0x00), "Off"), (UInt8(0x10), "")] {
                reply += [id, UInt8(name.utf8.count)] + Array(name.utf8)
            }
            return [reply]
        case MDRPayload.equalizerSet where model.hasEqualizerBands:
            guard p.count >= 4 else { return [] }
            if p[3] == 0 { eqPreset = p[2] } else {
                guard p.count == 4 + Int(p[3]) else { return [] }
                eqSteps = Array(p[4...])
                if !v1 { eqPreset = p[2] }
            }
            return [[MDRPayload.equalizerNotify, p[1], eqPreset, UInt8(eqSteps.count)] + eqSteps]
        case MDRPayload.equalizerGet where model.hasEqualizerBands:
            return [[MDRPayload.equalizerReply, p[1], eqPreset, UInt8(eqSteps.count)] + eqSteps]

        case MDRPayload.upscalingGet where p[1] == (v1 ? 0x01 : 0x00),
             MDRPayload.upscalingSet where p[1] == (v1 ? 0x01 : 0x00):
            guard model.hasConnectionPriority else { return [] }
            let isSet = p[0] == MDRPayload.upscalingSet
            if isSet { connectionPriority = p.last ?? 0 }
            let code = isSet ? MDRPayload.upscalingNotify : MDRPayload.upscalingReply
            return [v1 ? [code, 0x01, 0x00, connectionPriority] : [code, 0x00, connectionPriority]]

        case MDRPayload.systemGet where p[1] == (v1 ? 0x04 : 0xFF),
             0x26 where !v1:
            guard model.hasAutoPowerOff else { return [] }
            return [v1 ? [MDRPayload.systemReply, 0x04, 0x01, autoPowerOff] : [0x27, p[1], autoPowerOff]]
        case 0xF0 where v1 && p[1] == 0x04:
            guard model.hasAutoPowerOff else { return [] }
            return [[0xF1, 0x04, 0x03, 0x00, 0x01, 0x11]]
        case MDRPayload.systemSet where p[1] == (v1 ? 0x04 : 0xFF),
             0x28 where !v1:
            guard model.hasAutoPowerOff else { return [] }
            autoPowerOff = v1 ? p[3] : p[2]
            return [v1 ? [MDRPayload.systemNotify, 0x04, 0x01, autoPowerOff] : [0x29, p[1], autoPowerOff]]

        case MDRPayload.systemGet where p[1] == (v1 ? 0x03 : 0x01):
            guard model.hasAutoPause else { return [] }
            return [v1 ? [MDRPayload.systemReply, 0x03, 0x00, autoPause ? 1 : 0]
                       : [MDRPayload.systemReply, 0x01, autoPause ? 0 : 1]]
        case MDRPayload.systemSet where p[1] == (v1 ? 0x03 : 0x01):
            guard model.hasAutoPause else { return [] }
            autoPause = v1 ? p.last == 0x01 : p.last == 0x00
            return [v1 ? [MDRPayload.systemNotify, 0x03, 0x00, autoPause ? 1 : 0]
                       : [MDRPayload.systemNotify, 0x01, autoPause ? 0 : 1]]

        case MDRPayload.ambientButtonGet where p[1] == (v1 ? 0x05 : 0x0C):
            guard model.answersFeatureQueries else { return [] }
            return [stcOptions(MDRPayload.ambientButtonReply)]
        case MDRPayload.ambientButtonSet where p[1] == (v1 ? 0x05 : 0x0C):
            guard model.answersFeatureQueries else { return [] }
            stcSensitivity = v1 ? p[3] : p[2]
            stcTimeout = v1 ? p[5] : p[3]
            return [stcOptions(MDRPayload.ambientButtonNotify)]

        case 0xD0:
            guard let key = model.generalSettings[p[1]] else { return [] }
            let k: [UInt8] = Array(key.utf8)
            var reply: [UInt8] = v1 ? [0xD1, p[1], 0x00] : [0xD1, p[1], 0x00, 0x00]
            reply.append(UInt8(k.count))
            reply += k
            reply += v1 ? [0x00, 0x01] : [0x00]
            return [reply]
        case MDRPayload.generalSettingGet where model.generalSettings[p[1]] != nil:
            return [generalSettingState(MDRPayload.generalSettingReply, slot: p[1])]
        case MDRPayload.generalSettingSet where model.generalSettings[p[1]] != nil:
            guard p.count == 4 else { return [] }
            generalSettingValues[p[1]] = v1 ? p[3] == 0x01 : p[3] == 0x00
            return [generalSettingState(MDRPayload.generalSettingNotify, slot: p[1])]

        case 0x22 where v1 && p.count == 3, 0x24 where !v1 && p.count == 3:
            guard model.hasPowerOff else { return [] }
            poweredOff = true
            return []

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
            case .v2NoiseAdaptive: return p[1] == 0x19 ? [ancState(MDRPayload.ancReply)] : []
            }

        case MDRPayload.ancSet:
            var asNotify = p
            asNotify[0] = MDRPayload.ancNotify
            if case let .noiseAdaptiveSoundMode(mode, voice, level, adaptive, sensitivity)? =
                SonyPayloadDecoder.decode(asNotify, version: model.version) {
                guard model.ancLayout == .v2NoiseAdaptive else {
                    rejectedANCSets.append(p)
                    return []
                }
                soundMode = mode
                focusOnVoice = voice
                if mode == .ambientSound { ambientLevel = level }
                adaptiveAmbient = adaptive
                adaptiveSensitivity = sensitivity
                return [ancState(MDRPayload.ancNotify)]
            }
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
            guard model.answersFeatureQueries, p[1] == (v1 ? 0x02 : 0x01) else { return [] }
            return [dseeState(MDRPayload.upscalingReply)]
        case MDRPayload.upscalingSet:
            guard model.answersFeatureQueries, p[1] == (v1 ? 0x02 : 0x01), p.count == (v1 ? 4 : 3) else { return [] }
            dsee = p.last == 0x01
            return [dseeState(MDRPayload.upscalingNotify)]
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
            guard model.answersFeatureQueries, p[1] == (v1 ? 0x05 : 0x0C) else { return [] }
            return [speakToChatState(MDRPayload.systemReply)]
        case MDRPayload.systemSet where p[1] == (v1 ? 0x05 : 0x0C):
            guard model.answersFeatureQueries, p.count == 4 else { return [] }
            speakToChat = v1 ? p[3] == 0x01 : p[2] == 0x00
            return [speakToChatState(MDRPayload.systemNotify)]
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

    private func dseeState(_ code: UInt8) -> [UInt8] {
        model.version == .v1 ? [code, 0x02, 0x00, dsee ? 1 : 0] : [code, 0x01, dsee ? 1 : 0]
    }

    /// v2 inverts the flag (0x00 = on).
    private func speakToChatState(_ code: UInt8) -> [UInt8] {
        model.version == .v1 ? [code, 0x05, 0x01, speakToChat ? 1 : 0] : [code, 0x0C, speakToChat ? 0 : 1, 0x01]
    }

    private func stcOptions(_ code: UInt8) -> [UInt8] {
        model.version == .v1 ? [code, 0x05, 0x00, stcSensitivity, 0x00, stcTimeout]
                             : [code, 0x0C, stcSensitivity, stcTimeout]
    }

    private func generalSettingState(_ code: UInt8, slot: UInt8) -> [UInt8] {
        let on = generalSettingValues[slot] ?? false
        return model.version == .v1 ? [code, slot, 0x01, on ? 1 : 0] : [code, slot, 0x00, on ? 0 : 1]
    }

    private func buttonState(_ code: UInt8) -> [UInt8] {
        let sub: UInt8 = model.version == .v1 ? 0x06 : 0x03
        return [code, sub, 0x02, buttons.left.code(ambientCode: model.buttonAmbientCode),
                buttons.right.code(ambientCode: model.buttonAmbientCode)]
    }

    private func ambientButtonState(_ code: UInt8) -> [UInt8] {
        [code, 0x03, 0x01, model.ambientButtonVariant, 0x01, 0x00, ambientButtonCycle.rawValue]
    }

    private func optimizerResult(_ code: UInt8) -> [UInt8] {
        [code, 0x01, 0x01, 0x01, 0x01, optimizerPressure]
    }

    private func playbackState(_ code: UInt8) -> [UInt8] {
        model.version == .v1 ? [code, 0x01, 0x00, playback.rawValue] : [code, 0x01, 0x00, playback.rawValue, 0x00]
    }

    private func volumeState(_ code: UInt8) -> [UInt8] {
        model.version == .v1 ? [code, 0x01, 0x20, volume] : [code, 0x20, volume]
    }

    /// nil = this model doesn't have the listening mode of that type.
    private func listeningAvailable(type: UInt8) -> Bool? {
        if type == 0x04 { return model.hasCinema ? cinemaAvailable : nil }
        return type == model.backgroundMusicType ? backgroundMusicAvailable : nil
    }

    private func listeningState(_ code: UInt8, type: UInt8) -> [UInt8] {
        type == 0x04 ? [code, 0x04, cinemaOn ? 0x00 : 0x01]
                     : [code, type, backgroundMusicOn ? 0x00 : 0x01, backgroundMusicRoom.rawValue]
    }

    /// Current ANC state in this model's layout.
    private func ancState(_ code: UInt8) -> [UInt8] {
        var bytes = SonyCommand.setSoundMode(soundMode, focusOnVoice: focusOnVoice,
                                             ambientLevel: ambientLevel, layout: model.ancLayout,
                                             adaptive: adaptiveAmbient, adaptiveSensitivity: adaptiveSensitivity)
        bytes[0] = code
        if case .v1 = model.ancLayout { bytes[2] = soundMode == .off ? 0x00 : 0x01 }
        return bytes
    }
}
