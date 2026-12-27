import Foundation
public struct NWInterface: Sendable { public enum InterfaceType: Sendable { case wifi, cellular, wiredEthernet, loopback, other } }
public struct NWPath: Sendable, Equatable { public enum Status: Sendable { case satisfied, unsatisfied, requiresConnection }
  public var status: Status { .satisfied }; public var isExpensive: Bool { false }; public var isConstrained: Bool { false }
  public func usesInterfaceType(_ t: NWInterface.InterfaceType) -> Bool { t == .wifi } }
public final class NWPathMonitor: @unchecked Sendable { public init() {}; public var pathUpdateHandler: (@Sendable (NWPath) -> Void)?; public var currentPath: NWPath { NWPath() }
  public func start(queue: DispatchQueue) {}; public func cancel() {} }
