import CoreAudio
import Dispatch
import Foundation
import Synchronization

@MainActor extension SystemOutputModel {
    convenience init() { self.init(backend: HALSystemOutputBackend()) }
}

@MainActor final class HALSystemOutputBackend: SystemOutputBackend {
    // The same listener, epoch and confirmation rules apply to both
    // directions. Direction is immutable for the lifetime of this backend.
    enum Direction { case input, output }
    private let direction: Direction
    init(direction: Direction = .output) { self.direction = direction }
    var scope: AudioObjectPropertyScope {
        direction == .input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }
    var defaultSelector: AudioObjectPropertySelector {
        direction == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    private func currentDevice() -> AudioObjectID {
        (try? HAL.value(system, defaultSelector, AudioObjectID(0))) ?? 0
    }

    private struct Listener {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private final class Epoch: Sendable {
        let value = Atomic<UInt64>(0)
    }

    private let epoch = Epoch()
    private let queue = DispatchQueue(label: "com.aruistar.mixglide.system-output")
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var changed: (@MainActor @Sendable () -> Void)?
    private var systemListeners: [Listener] = []
    private var deviceListeners: [Listener] = []
    private var watchedDevice: SystemOutputDevice?
    private var watchedProperties: Set<AudioObjectPropertySelector> = []
    private var monitoring = SystemOutputMonitoring(volume: false, mute: false)
    var topologyEpoch: UInt64 { epoch.value.load(ordering: .sequentiallyConsistent) }

    func startObserving(_ changed: @escaping @MainActor @Sendable () -> Void) -> Bool {
        self.changed = changed
        for selector in [defaultSelector, kAudioHardwarePropertyDevices] {
            guard let listener = listen(system, HAL.address(selector), topology: true) else {
                stopObserving()
                return false
            }
            systemListeners.append(listener)
        }
        return true
    }

    func stopObserving() {
        changed = nil
        remove(deviceListeners)
        remove(systemListeners)
        deviceListeners.removeAll()
        systemListeners.removeAll()
        watchedDevice = nil
        watchedProperties = []
        monitoring = SystemOutputMonitoring(volume: false, mute: false)
    }

    func read() -> SystemOutputReading? {
        let object = currentDevice()
        guard object != 0,
              (try? HAL.value(object, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1,
              let uid = try? HAL.string(object, kAudioDevicePropertyDeviceUID), !uid.isEmpty, !AudioManagementPolicy.isMixerOutput(uid),
              let name = try? HAL.string(object, kAudioObjectPropertyName), !name.isEmpty else { return nil }
        let transport = try? HAL.value(object, kAudioDevicePropertyTransportType, UInt32(0))
        let streams = try? HAL.ids(object, kAudioDevicePropertyStreams, scope: scope)
        let unsupported: Set<UInt32> = [kAudioDeviceTransportTypeUnknown, kAudioDeviceTransportTypeVirtual,
                                        kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAirPlay]
        let native = transport.map { !unsupported.contains($0) } == true
            && streams?.isEmpty == false && AudioManagementPolicy.supportsVolumeControl(uid)
        let device = SystemOutputDevice(objectID: object, uid: uid)
        let volume = native ? OutputVolumeControl.read { control in
            guard HAL.canWriteVolume(object, control: control, scope: scope) else { return nil }
            return try? HAL.value(object, control.selector, Float32(0), scope: scope)
        } : nil
        var muteAddress = scoped(kAudioDevicePropertyMute)
        var writable: DarwinBoolean = false
        let hasMute = native && AudioObjectHasProperty(object, &muteAddress)
        let checkedMute = hasMute && AudioObjectIsPropertySettable(object, &muteAddress, &writable) == noErr
        let mute: UInt32? = checkedMute && writable.boolValue
            ? try? HAL.value(object, kAudioDevicePropertyMute, UInt32(0), scope: scope) : nil
        let muteReadFailed = streams == nil || transport == nil || (hasMute && (!checkedMute ||
            (writable.boolValue && (mute ?? 2) > 1)))
        guard currentDevice() == object else { return nil }
        return SystemOutputReading(device: device, name: name,
                                   volume: volume?.value,
                                   muted: mute.flatMap { $0 <= 1 ? $0 == 1 : nil },
                                   volumeControl: volume?.control ?? .main, muteReadFailed: muteReadFailed)
    }

    func outputInventory() -> SystemOutputInventory? {
        guard let devices = eligibleOutputs() else { return nil }
        return SystemOutputInventory(options: devices.map { $0.option }, canSetDefault: canSetDefault())
    }

    func switchOutput(uid: String, from device: SystemOutputDevice, epoch: UInt64) -> Bool {
        guard epoch == topologyEpoch, canSetDefault(),
              let target = eligibleOutputs()?.first(where: { $0.option.uid == uid }),
              target.id != device.objectID, uid != device.uid,
              eligibleOutput(target.id)?.uid == uid,
              (try? HAL.string(device.objectID, kAudioDevicePropertyDeviceUID)) == device.uid,
              currentDevice() == device.objectID, epoch == topologyEpoch else { return false }
        var address = HAL.address(defaultSelector)
        var objectID = target.id
        return AudioObjectSetPropertyData(system, &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &objectID) == noErr
    }

    private func canSetDefault() -> Bool {
        var address = HAL.address(defaultSelector)
        var writable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(system, &address, &writable) == noErr && writable.boolValue
    }

    private func eligibleOutputs() -> [(id: AudioObjectID, option: SystemOutputOption)]? {
        guard let ids = try? HAL.ids(system, kAudioHardwarePropertyDevices) else { return nil }
        let matches = ids.compactMap { id in eligibleOutput(id).map { (id: id, option: $0) } }
        return Dictionary(grouping: matches, by: { $0.option.uid }).values.compactMap { rows in
            rows.count == 1 ? rows.first : nil
        }.sorted {
            let order = $0.option.name.localizedStandardCompare($1.option.name)
            return order == .orderedSame ? $0.option.uid < $1.option.uid : order == .orderedAscending
        }
    }

    private func eligibleOutput(_ object: AudioObjectID) -> SystemOutputOption? {
        guard object != 0,
              (try? HAL.value(object, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1,
              (try? HAL.value(object, kAudioDevicePropertyDeviceCanBeDefaultDevice, UInt32(0),
                              scope: scope)) == 1,
              let streams = try? HAL.ids(object, kAudioDevicePropertyStreams, scope: scope),
              !streams.isEmpty,
              let uid = try? HAL.string(object, kAudioDevicePropertyDeviceUID), !uid.isEmpty, !AudioManagementPolicy.isMixerOutput(uid),
              let name = try? HAL.string(object, kAudioObjectPropertyName), !name.isEmpty else { return nil }
        return SystemOutputOption(uid: uid, name: name)
    }

    func monitor(_ reading: SystemOutputReading?) -> SystemOutputMonitoring {
        var requested: Set<AudioObjectPropertySelector> = []
        if let control = reading?.activeControl {
            requested.insert(control.selector)
        }
        if reading?.muted != nil { requested.insert(kAudioDevicePropertyMute) }
        // Do not cache a failed registration as a working subscription.
        if watchedDevice == reading?.device, watchedProperties == requested,
           reading == nil || (!deviceListeners.isEmpty &&
               (reading?.volume == nil || monitoring.volume) &&
               (reading?.muted == nil || monitoring.mute)) { return monitoring }
        remove(deviceListeners)
        deviceListeners.removeAll()
        watchedDevice = reading?.device
        watchedProperties = requested
        monitoring = SystemOutputMonitoring(volume: false, mute: false)
        guard let device = reading?.device, !systemListeners.isEmpty else { return monitoring }
        for selector in [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceUID,
                         kAudioObjectPropertyName, kAudioObjectPropertyControlList] {
            guard let listener = listen(device.objectID, HAL.address(selector), topology: selector != kAudioObjectPropertyName) else {
                remove(deviceListeners)
                deviceListeners.removeAll()
                return monitoring
            }
            deviceListeners.append(listener)
        }
        for selector in requested {
            if let listener = listen(device.objectID, scoped(selector), topology: false) {
                deviceListeners.append(listener)
                if selector == reading?.activeControl?.selector { monitoring.volume = true }
                if selector == kAudioDevicePropertyMute { monitoring.mute = true }
            }
        }
        return monitoring
    }

    func write(_ change: SystemOutputChange, to device: SystemOutputDevice, epoch: UInt64) -> Bool {
        guard epoch == topologyEpoch, let live = read(), live.device == device else { return false }
        switch change {
        case let .volume(value):
            guard let control = live.activeControl, monitoring.volume,
                  device == watchedDevice, watchedProperties.contains(control.selector),
                  value.isFinite, (0...1).contains(value) else { return false }
            return set(Float32(value), device: device, selector: control.selector, epoch: epoch)
        case let .mute(muted):
            guard live.muted != nil, monitoring.mute, watchedDevice == device else { return false }
            return set(UInt32(muted ? 1 : 0), device: device, selector: kAudioDevicePropertyMute, epoch: epoch)
        }
    }

    private func set<T: BitwiseCopyable>(_ value: T, device: SystemOutputDevice, selector: AudioObjectPropertySelector,
                                        epoch: UInt64) -> Bool {
        var address = scoped(selector)
        var value = value
        // HAL provides no atomic default-device compare-and-set. Recheck immediately
        // before writing to the captured object, never to a newly looked-up object.
        guard epoch == topologyEpoch,
              (try? HAL.string(device.objectID, kAudioDevicePropertyDeviceUID)) == device.uid,
              (try? HAL.value(device.objectID, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1,
              currentDevice() == device.objectID, epoch == topologyEpoch else { return false }
        return AudioObjectSetPropertyData(device.objectID, &address, 0, nil,
                                          UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    private func scoped(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        HAL.address(selector, scope)
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, topology: Bool) -> Listener? {
        var address = address
        let epoch = epoch
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            if topology { _ = epoch.value.wrappingAdd(1, ordering: .sequentiallyConsistent) }
            Task { @MainActor [weak self] in self?.changed?() }
        }
        guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return nil }
        return Listener(object: object, address: address, block: block)
    }

    private func remove(_ listeners: [Listener]) {
        for listener in listeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.object, &address, queue, listener.block)
        }
    }
}
