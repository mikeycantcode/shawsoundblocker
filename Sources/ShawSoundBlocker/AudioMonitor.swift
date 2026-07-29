import Accelerate
import AppKit
import AudioToolbox
import CoreAudio
import Foundation

/// Taps the system audio output and publishes band levels plus the names of the
/// apps currently making sound.
///
/// Uses CoreAudio process taps (macOS 14.4+): a global tap feeding a private
/// aggregate device, which we read from an IO block. This requires the user to
/// grant "System Audio Recording" the first time it starts.
final class AudioMonitor: ObservableObject {
    static let bandCount = 24

    @Published private(set) var bands: [Float] = Array(repeating: 0, count: AudioMonitor.bandCount)
    @Published private(set) var sources: [String] = []
    @Published private(set) var isRunning = false
    @Published private(set) var failure: String?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var sourcePoll: Timer?

    private let analyzer = SpectrumAnalyzer(bandCount: AudioMonitor.bandCount)
    /// Guards `bands` decay when audio stops delivering buffers.
    private var lastBufferAt = Date.distantPast

    deinit { stop() }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        do {
            try openTap()
            isRunning = true
            failure = nil
            sourcePoll = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.refreshSources()
            }
            refreshSources()
        } catch {
            failure = (error as? MonitorError)?.description ?? error.localizedDescription
            stop()
        }
    }

    func stop() {
        sourcePoll?.invalidate()
        sourcePoll = nil

        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        isRunning = false
        bands = Array(repeating: 0, count: Self.bandCount)
        sources = []
    }

    // MARK: - Tap setup

    private func openTap() throws {
        let outputUID = try defaultOutputUID()

        // A global tap: everything the machine plays, minus nothing.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.isPrivate = true
        description.muteBehavior = .unmuted

        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr,
              tapID != kAudioObjectUnknown else {
            throw MonitorError.tapDenied
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Shaw Sound Blocker Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr,
              aggregateID != kAudioObjectUnknown else {
            throw MonitorError.aggregateFailed
        }

        let format = try tapFormat()
        analyzer.prepare(sampleRate: format.mSampleRate)

        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) {
            [weak self] _, inputData, _, _, _ in
            self?.consume(inputData)
        }
        guard status == noErr, let ioProcID else { throw MonitorError.ioProcFailed }
        guard AudioDeviceStart(aggregateID, ioProcID) == noErr else { throw MonitorError.ioProcFailed }
    }

    /// Called on the realtime IO thread — no allocation, no locks.
    private func consume(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first,
              let data = first.mData else { return }

        let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let samples = UnsafeBufferPointer(
            start: data.assumingMemoryBound(to: Float.self), count: count)

        guard let result = analyzer.process(samples) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastBufferAt = Date()
            self.bands = result
        }
    }

    // MARK: - What's playing

    private func refreshSources() {
        var names: [String] = []
        for process in Self.audioProcessObjects() {
            guard Self.boolProperty(process, kAudioProcessPropertyIsRunningOutput) else { continue }
            guard let pid = Self.pidProperty(process),
                  let app = NSRunningApplication(processIdentifier: pid),
                  let name = app.localizedName else { continue }
            if !names.contains(name) { names.append(name) }
        }
        if names != sources { sources = names }

        // Buffers stop arriving when nothing plays; let the chart fall to zero.
        if Date().timeIntervalSince(lastBufferAt) > 0.5, bands.contains(where: { $0 > 0 }) {
            bands = Array(repeating: 0, count: Self.bandCount)
        }
    }

    // MARK: - CoreAudio helpers

    private func defaultOutputUID() throws -> String {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            throw MonitorError.noOutputDevice
        }

        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &uidSize, &uid) == noErr else {
            throw MonitorError.noOutputDevice
        }
        return uid as String
    }

    private func tapFormat() throws -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr,
              format.mSampleRate > 0 else {
            throw MonitorError.aggregateFailed
        }
        return format
    }

    private static func audioProcessObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func boolProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
            return false
        }
        return value != 0
    }

    private static func pidProperty(_ object: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid) == noErr,
              pid > 0 else { return nil }
        return pid
    }

    enum MonitorError: Error, CustomStringConvertible {
        case tapDenied
        case aggregateFailed
        case ioProcFailed
        case noOutputDevice

        var description: String {
            switch self {
            case .tapDenied:
                return "Allow System Audio Recording in Privacy & Security."
            case .aggregateFailed:
                return "Couldn't attach to the output device."
            case .ioProcFailed:
                return "Couldn't start the audio stream."
            case .noOutputDevice:
                return "No audio output device found."
            }
        }
    }
}
