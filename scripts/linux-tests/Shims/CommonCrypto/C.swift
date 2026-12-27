import Foundation
public let kCCDecrypt = 1, kCCAlgorithmDES = 1, kCCOptionPKCS7Padding = 1, kCCOptionECBMode = 2, kCCKeySizeDES = 8, kCCBlockSizeDES = 8, kCCSuccess = 0
public typealias CCOperation = UInt32; public typealias CCAlgorithm = UInt32; public typealias CCOptions = UInt32; public typealias CCCryptorStatus = Int32
/// No DES on Linux: always refuses.
public func CCCrypt(_ op: CCOperation, _ alg: CCAlgorithm, _ options: CCOptions, _ key: UnsafeRawPointer?, _ keyLength: Int, _ iv: UnsafeRawPointer?, _ dataIn: UnsafeRawPointer?, _ dataInLength: Int, _ dataOut: UnsafeMutableRawPointer?, _ available: Int, _ moved: UnsafeMutablePointer<Int>?) -> CCCryptorStatus { -4300 }
