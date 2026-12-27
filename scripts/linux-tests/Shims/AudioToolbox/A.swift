import Foundation
public typealias AudioFormatID = UInt32
public typealias OSStatus = Int32
public let noErr: OSStatus = 0
public let kAudioFormatEnhancedAC3: AudioFormatID = 0x65632D33
public let kAudioFormatProperty_Decoders: UInt32 = 0x61766465
public let kAudioFormatUnsupportedDataFormatError: OSStatus = 0x666D743F
public func AudioFormatGetPropertyInfo(_ p: UInt32, _ n: UInt32, _ spec: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>) -> OSStatus { size.pointee = 12; return noErr }
public struct AudioClassDescription { public var mType: UInt32 = 0, mSubType: UInt32 = 0, mManufacturer: UInt32 = 0; public init() {}; public init(mType: UInt32, mSubType: UInt32, mManufacturer: UInt32) {} }
public func AudioFormatGetProperty(_ p: UInt32, _ n: UInt32, _ spec: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>?, _ out: UnsafeMutableRawPointer?) -> OSStatus { noErr }
