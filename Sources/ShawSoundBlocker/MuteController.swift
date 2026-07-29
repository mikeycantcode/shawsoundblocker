import CoreAudio
import Foundation

/// Mutes and restores the default output device (SPEC §5, v1).
///
/// Devices are inconsistent about which volume properties they expose: some have a
/// settable main-element scalar, some only per-channel scalars, some a boolean mute
/// and no scalar at all, and aggregate/virtual devices often have none of it. Every
/// path here is best-effort and reports whether it actually did anything.
///
/// The pre-mute volume is written to UserDefaults the instant we mute so a crash
/// mid-ad can't strand the user at zero — `init` restores any value left behind.
@MainActor
final class MuteController: ObservableObject {
    @Published private(set) var isMuted = false

    private enum Key {
        static let savedVolume = "muteController.savedVolume"
    }

    private let defaults: UserDefaults

    /// Volume to put back on `restore()`. Mirrored in UserDefaults.
    private var savedVolume: Float? {
        didSet {
            if let savedVolume {
                defaults.set(savedVolume, forKey: Key.savedVolume)
            } else {
                defaults.removeObject(forKey: Key.savedVolume)
            }
        }
    }

    /// Set only if we were the ones who flipped the device's boolean mute.
    private var didSetMuteFlag = false

    /// Guards our own writes from coming back as "the user changed the volume".
    private var lastWrittenValue: Float?
    private var suppressUntil = Date.distantPast

    private var listenerDevice = AudioObjectID(kAudioObjectUnknown)
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recoverAfterCrash()
        observeDefaultDevice()
        observeVolume()
    }

    deinit {
        // Listener teardown touches only CoreAudio; safe off the main actor.
        let device = listenerDevice
        if let volumeListener, device != kAudioObjectUnknown {
            for address in Self.volumeAddresses(device) {
                AudioObjectRemovePropertyListenerBlock(device, [address], .main, volumeListener)
            }
        }
        if let deviceListener {
            var address = Self.defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
        }
    }

    // MARK: - Mute / restore

    /// Stores the current output volume and takes the device to silence.
    func mute() {
        guard !isMuted else { return }
        guard let device = Self.defaultOutputDevice() else { return }

        if let current = readVolume(device) {
            savedVolume = current
            write(volume: 0, to: device)
        }
        // Some devices only have the boolean; set it whenever it's available.
        if setMuteFlag(true, on: device) {
            didSetMuteFlag = true
        }

        // Nothing worked — don't claim a mute we didn't perform.
        guard savedVolume != nil || didSetMuteFlag else { return }
        isMuted = true
    }

    /// Puts the stored volume back exactly, then clears it.
    func restore() {
        guard let device = Self.defaultOutputDevice() else {
            savedVolume = nil
            didSetMuteFlag = false
            isMuted = false
            return
        }

        if didSetMuteFlag {
            _ = setMuteFlag(false, on: device)
            didSetMuteFlag = false
        }
        if let savedVolume {
            write(volume: savedVolume, to: device)
        }
        savedVolume = nil
        isMuted = false
    }

    /// The user moved the volume themselves. Their setting becomes the new baseline
    /// and the value we stashed is abandoned (SPEC §5).
    func noteExternalVolumeChange(_ newValue: Float) {
        guard isMuted else { return }
        savedVolume = nil
        didSetMuteFlag = false
        isMuted = false
        lastWrittenValue = newValue
    }

    /// A crash while muted leaves a value on disk; put it back before anything else.
    private func recoverAfterCrash() {
        guard defaults.object(forKey: Key.savedVolume) != nil else { return }
        let stranded = defaults.float(forKey: Key.savedVolume)
        defaults.removeObject(forKey: Key.savedVolume)
        guard stranded > 0, let device = Self.defaultOutputDevice() else { return }
        _ = setMuteFlag(false, on: device)
        write(volume: stranded, to: device)
    }

    // MARK: - Volume access

    /// Main element first; per-channel scalars as the fallback.
    private func readVolume(_ device: AudioObjectID) -> Float? {
        var address = Self.volumeAddress(element: kAudioObjectPropertyElementMain)
        if let value = Self.scalar(device, &address) { return value }

        var values: [Float] = []
        for channel in Self.channelElements(device) {
            var channelAddress = Self.volumeAddress(element: channel)
            if let value = Self.scalar(device, &channelAddress) { values.append(value) }
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }

    private func write(volume: Float, to device: AudioObjectID) {
        let clamped = min(max(volume, 0), 1)
        lastWrittenValue = clamped
        suppressUntil = Date().addingTimeInterval(0.5)

        var address = Self.volumeAddress(element: kAudioObjectPropertyElementMain)
        if Self.setScalar(device, &address, clamped) { return }

        for channel in Self.channelElements(device) {
            var channelAddress = Self.volumeAddress(element: channel)
            _ = Self.setScalar(device, &channelAddress, clamped)
        }
    }

    /// Returns whether the device actually accepted the boolean mute.
    private func setMuteFlag(_ on: Bool, on device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard Self.isSettable(device, &address) else { return false }
        var value: UInt32 = on ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
    }

    // MARK: - Listeners

    /// Watch the volume scalar so we can tell a user adjustment from our own writes.
    private func observeVolume() {
        guard let device = Self.defaultOutputDevice() else { return }
        listenerDevice = device

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let current = self.readVolume(device) else { return }
                // Our own write echoing back.
                if Date() < self.suppressUntil,
                   let last = self.lastWrittenValue,
                   abs(last - current) < 0.001 { return }
                self.noteExternalVolumeChange(current)
            }
        }
        volumeListener = block
        for address in Self.volumeAddresses(device) {
            AudioObjectAddPropertyListenerBlock(device, [address], .main, block)
        }
    }

    private func removeVolumeObservers() {
        guard let volumeListener, listenerDevice != kAudioObjectUnknown else { return }
        for address in Self.volumeAddresses(listenerDevice) {
            AudioObjectRemovePropertyListenerBlock(listenerDevice, [address], .main, volumeListener)
        }
        self.volumeListener = nil
        listenerDevice = AudioObjectID(kAudioObjectUnknown)
    }

    /// The default output device can change under us; re-point the volume listener.
    private func observeDefaultDevice() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.removeVolumeObservers()
                self.savedVolume = nil
                self.didSetMuteFlag = false
                self.isMuted = false
                self.observeVolume()
            }
        }
        deviceListener = block
        var address = Self.defaultDeviceAddress
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    // MARK: - CoreAudio helpers

    nonisolated private static var defaultDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func defaultOutputDevice() -> AudioObjectID? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = defaultDeviceAddress
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    nonisolated private static func volumeAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element)
    }

    /// Main element plus every output channel, for listener registration.
    nonisolated private static func volumeAddresses(_ device: AudioObjectID) -> [AudioObjectPropertyAddress] {
        [volumeAddress(element: kAudioObjectPropertyElementMain)]
            + channelElements(device).map { volumeAddress(element: $0) }
    }

    /// Output channel elements, numbered from 1.
    nonisolated private static func channelElements(_ device: AudioObjectID) -> [AudioObjectPropertyElement] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return [] }

        let list = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self))
        let channels = list.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard channels > 0 else { return [] }
        return (1...channels).map { AudioObjectPropertyElement($0) }
    }

    nonisolated private static func scalar(_ device: AudioObjectID,
                               _ address: inout AudioObjectPropertyAddress) -> Float? {
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    nonisolated private static func setScalar(_ device: AudioObjectID,
                                  _ address: inout AudioObjectPropertyAddress,
                                  _ value: Float) -> Bool {
        guard isSettable(device, &address) else { return false }
        var value = Float32(value)
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
    }

    nonisolated private static func isSettable(_ device: AudioObjectID,
                                   _ address: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }
}
