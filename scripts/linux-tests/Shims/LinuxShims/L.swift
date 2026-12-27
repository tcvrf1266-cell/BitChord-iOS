@_exported import Foundation
@_exported import FoundationNetworking
@_exported import FoundationXML
extension URL {
    public static var applicationSupportDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    public static var cachesDirectory: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    public static var documentsDirectory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
}
@discardableResult public func autoreleasepool<R>(invoking body: () throws -> R) rethrows -> R { try body() }
/// NSNumber's own way of telling a JSON true from a 1, where Apple's code asks CoreFoundation.
public func CFGetTypeID(_ n: NSNumber) -> Int { String(cString: n.objCType) == "c" || String(cString: n.objCType) == "B" ? 1 : 0 }
public func CFBooleanGetTypeID() -> Int { 1 }
extension NSData {
    public enum CompressionAlgorithm: Sendable { case zlib, lzfse, lz4, lzma }
    /// The bytes as they are: enough for a round trip through the same machine.
    public func compressed(using: CompressionAlgorithm) throws -> NSData { self }
    public func decompressed(using: CompressionAlgorithm) throws -> NSData { self }
}
public let kCFErrorDomainCFNetwork = "kCFErrorDomainCFNetwork"
extension URLSession {
    /// Foundation on Linux has no byte stream: the whole answer, handed out a byte at a time.
    public struct AsyncBytes: AsyncSequence, Sendable {
        public typealias Element = UInt8
        let data: Data
        public let task: URLSessionTask
        public struct Iterator: AsyncIteratorProtocol { var left: Data.Iterator; public mutating func next() async throws -> UInt8? { left.next() } }
        public func makeAsyncIterator() -> Iterator { Iterator(left: data.makeIterator()) }
    }
    public func bytes(for request: URLRequest) async throws -> (AsyncBytes, URLResponse) {
        let (data, response) = try await self.data(for: request)
        return (AsyncBytes(data: data, task: dataTask(with: request)), response)
    }
}
/// Darwin's clock in one call, for the one clock asked of it (the monotonic one).
public func clock_gettime_nsec_np(_ clock: clockid_t) -> UInt64 {
    var time = timespec()
    clock_gettime(clock, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}
