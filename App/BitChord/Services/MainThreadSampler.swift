import Darwin
import Foundation
import MachO

/// Reads the main thread's call stack from another thread, for ``MainThreadStallWatch``: which
/// code held the main thread when it stopped answering. A log that only says "the main thread
/// hasn't answered for 3.5 s" can't be fixed; one with the stack can.
///
/// The main thread is suspended for the few microseconds the read takes. Nothing runs meanwhile
/// that could need a lock it holds: the frame buffer is allocated before the suspension and filled
/// with kernel reads (`vm_read_overwrite`, which never faults on a bad pointer), and symbols are
/// looked up only after it resumes.
enum MainThreadSampler {
    /// The main thread's port, taken on the main thread at launch (``prepare()``).
    nonisolated(unsafe) private static var mainThread: thread_act_t = 0

    static let maxFrames = 40
    /// Return addresses saved by arm64e system code carry a pointer signature in their high bits;
    /// every user address fits under this.
    static let addressMask: UInt = 0x0000_000F_FFFF_FFFF

    /// Called once, on the main thread.
    static func prepare() {
        guard Thread.isMainThread, mainThread == 0 else { return }
        mainThread = mach_thread_self()
    }

    /// The main thread's return addresses, innermost first; nil when it couldn't be read.
    static func capture() -> [UInt]? {
        #if arch(arm64)
        let thread = mainThread
        guard thread != 0 else { return nil }
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)
        defer { buffer.deallocate() }
        var count = 0
        guard thread_suspend(thread) == KERN_SUCCESS else { return nil }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) {
                thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &stateCount)
            }
        }
        if read == KERN_SUCCESS {
            buffer[0] = UInt(state.__pc) & addressMask
            count = 1
            let link = UInt(state.__lr) & addressMask
            if link != 0 {
                buffer[1] = link
                count = 2
            }
            // Frame records: [fp] is the caller's fp, [fp + 8] the return address into it.
            var frame = UInt(state.__fp)
            var record: (UInt, UInt) = (0, 0)
            while count < maxFrames, frame != 0, frame & 0x7 == 0 {
                var size: vm_size_t = 0
                let ok = withUnsafeMutablePointer(to: &record) { pointer -> Bool in
                    vm_read_overwrite(mach_task_self_, vm_address_t(frame), vm_size_t(16),
                                      vm_address_t(UInt(bitPattern: pointer)), &size) == KERN_SUCCESS && size == 16
                }
                guard ok else { break }
                let returnAddress = record.1 & addressMask
                guard returnAddress != 0 else { break }
                buffer[count] = returnAddress
                count += 1
                // The stack grows down: a caller's record always sits higher.
                guard record.0 > frame else { break }
                frame = record.0
            }
        }
        thread_resume(thread)
        return count > 0 ? Array(UnsafeBufferPointer(start: buffer, count: count)) : nil
        #else
        return nil
        #endif
    }

    /// One line per frame: "#3 BitChord +0x1a2b3c PlayerController.foo() + 72". The offset is from
    /// the image's start, so a frame resolves against the shipped binary's symbols whatever its
    /// slide; the name is dyld's nearest symbol.
    static func describe(_ frames: [UInt]) -> [String] {
        frames.enumerated().map { index, address in
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0,
                  let base = info.dli_fbase else {
                return "#\(index) 0x\(String(address, radix: 16))"
            }
            let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            var line = "#\(index) \(image) +0x\(String(address &- UInt(bitPattern: base), radix: 16))"
            if let name = info.dli_sname, let start = info.dli_saddr {
                line += " " + String(demangle(String(cString: name)).prefix(140)) + " + \(address &- UInt(bitPattern: start))"
            }
            return line
        }
    }

    /// The main executable's LC_UUID, so a logged stack is resolved against the build that made it.
    static func mainImageUUID() -> String? {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.assumingMemoryBound(to: load_command.self).pointee
            if load.cmd == UInt32(LC_UUID) {
                return UUID(uuid: command.assumingMemoryBound(to: uuid_command.self).pointee.uuid).uuidString
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return nil
    }

    private static func demangle(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s") else { return name }
        return name.withCString { pointer -> String in
            guard let demangled = _swiftDemangle(pointer, UInt(strlen(pointer)), nil, nil, 0) else { return name }
            defer { free(demangled) }
            return String(cString: demangled)
        }
    }
}

@_silgen_name("swift_demangle")
private func _swiftDemangle(_ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: UInt,
                            _ outputBuffer: UnsafeMutablePointer<CChar>?, _ outputBufferSize: UnsafeMutablePointer<UInt>?,
                            _ flags: UInt32) -> UnsafeMutablePointer<CChar>?
