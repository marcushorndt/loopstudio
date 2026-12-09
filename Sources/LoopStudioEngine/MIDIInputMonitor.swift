import CoreMIDI
import Foundation

/// Listens to every MIDI source and hands each channel message to `handler`.
/// New devices that appear later are connected too.
public final class MIDIInputMonitor: @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let lock = NSLock()
    private var _handler: (@Sendable (UInt8, UInt8, UInt8, Int32, UInt64) -> Void)?

    /// Called on a CoreMIDI thread with status, data1, data2, the unique ID of the source, and the
    /// host time stamp of the packet (0 means "now").
    public var handler: (@Sendable (UInt8, UInt8, UInt8, Int32, UInt64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }

    public private(set) var sourceCount = 0

    public init() {
        guard MIDIService.ready else { return }
        MIDIClientCreateWithBlock("LoopStudio" as CFString, &client) { [weak self] notification in
            let id = notification.pointee.messageID
            if id == .msgObjectAdded || id == .msgObjectRemoved || id == .msgSetupChanged { self?.connectAll() }
        }
        MIDIInputPortCreateWithBlock(client, "Input" as CFString, &port) { [weak self] list, source in
            self?.receive(list, source: Int32(truncatingIfNeeded: Int(bitPattern: source)))
        }
        connectAll()
    }

    deinit {
        guard client != 0 else { return }
        MIDIPortDispose(port)
        MIDIClientDispose(client)
    }

    private func connectAll() {
        let n = MIDIGetNumberOfSources()
        sourceCount = n
        for i in 0..<n {
            let source = MIDIGetSource(i)
            var uid: Int32 = 0
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uid)
            MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: Int(uid)))
        }
    }

    private func receive(_ list: UnsafePointer<MIDIPacketList>, source: Int32) {
        guard let handler else { return }
        var packet = UnsafeRawPointer(list).advanced(by: MemoryLayout<UInt32>.size).assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<list.pointee.numPackets {
            let length = Int(packet.pointee.length), time = packet.pointee.timeStamp
            withUnsafeBytes(of: packet.pointee.data) { raw in
                // A packet may be longer than the 256 bytes the struct declares. Only the declared bytes are read.
                let available = min(length, raw.count)
                var i = 0
                while i < available {
                    let status = raw[i]
                    guard status >= 0x80 else { i += 1; continue }       // running status is not handled
                    if status >= 0xF0 { i += 1; continue }              // system messages are ignored
                    let size = (status & 0xF0 == 0xC0 || status & 0xF0 == 0xD0) ? 2 : 3
                    guard i + size <= available else { break }
                    handler(status, raw[i + 1], size == 3 ? raw[i + 2] : 0, source, time)
                    i += size
                }
            }
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
    }
}
