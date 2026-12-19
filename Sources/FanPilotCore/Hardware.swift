import CSMC
import Foundation
import IOKit

public struct FanReading: Codable, Equatable, Sendable {
    public var actual: Double
    public var target: Double?
    public var minimum: Double?
    public var maximum: Double?
    public var mode: UInt8?
    public var bounds: RPMBounds? { RPMBounds(minimum: minimum, maximum: maximum) }
    public var isAutomaticMode: Bool { Self.isAutomaticMode(mode) }

    public static func isAutomaticMode(_ mode: UInt8?) -> Bool { mode == 0 || mode == 3 }

    public var canRunProbe: Bool {
        guard let target else { return false }
        return max(actual, target) <= 1600
    }
}

public struct RPMBounds: Equatable, Sendable {
    public let minimum: Double
    public let maximum: Double

    public init?(minimum: Double?, maximum: Double?) {
        guard let minimum, let maximum, minimum.isFinite, maximum.isFinite,
              minimum >= 500, maximum <= 10_000, minimum < maximum else { return nil }
        self.minimum = minimum
        self.maximum = maximum
    }

    public func clamp(_ rpm: Double) -> Double { min(maximum, max(minimum, rpm)) }
}

public struct Telemetry: Codable, Equatable, Sendable {
    public let date: Date
    public let cpuSensors: TemperatureReading
    public let gpuSensors: TemperatureReading
    public let fan: FanReading?
    public let identity: HardwareIdentity
    private let thermalStateRawValue: Int

    public var thermalState: ProcessInfo.ThermalState {
        ProcessInfo.ThermalState(rawValue: thermalStateRawValue) ?? .critical
    }

    init(date: Date, cpuSensors: TemperatureReading, gpuSensors: TemperatureReading,
         fan: FanReading?, identity: HardwareIdentity, thermalState: ProcessInfo.ThermalState) {
        self.date = date
        self.cpuSensors = cpuSensors
        self.gpuSensors = gpuSensors
        self.fan = fan
        self.identity = identity
        thermalStateRawValue = thermalState.rawValue
    }

    public var cpu: Double? { cpuSensors.complete }
    public var gpu: Double? { gpuSensors.complete }
    public var highestObservedTemperature: Double? {
        [cpuSensors.hottest, gpuSensors.hottest].compactMap { $0 }.max()
    }

    public var controlTemperature: Double? {
        guard let cpu, let gpu else { return nil }
        return max(cpu, gpu)
    }

    public var adaptiveTemperature: Double? {
        guard let cpu = cpuSensors.hottest, let gpu = gpuSensors.hottest,
              cpuSensors.total - cpuSensors.available + gpuSensors.total - gpuSensors.available <= 1 else {
            return nil
        }
        return max(cpu, gpu)
    }
}

public struct HardwareIdentity: Codable, Equatable, Sendable {
    public let model: String
    public let systemVersion: String
    public let build: String
    public let verified: Bool

    public init(model: String, systemVersion: String, build: String = "", verified: Bool) {
        self.model = model
        self.systemVersion = systemVersion
        self.build = build
        self.verified = verified
    }

    public var mismatchSummary: String? {
        guard !verified else { return nil }
        if model != "Mac16,10" {
            return "当前机型（\(model.isEmpty ? "未知" : model)）不在主动控制适配范围内，已启用只读监测模式。"
        }
        let detail = build.isEmpty ? systemVersion : "\(systemVersion) (\(build))"
        return "当前系统版本（macOS \(detail)）与已验证版本不同，已切换为只读监测模式以保护硬件。"
    }

    public static var current: Self {
        let model = systemString("hw.model")
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = systemString("kern.osversion")
        let versionString = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return Self(
            model: model, systemVersion: versionString, build: build,
            verified: supportsControl(model: model, systemVersion: versionString, build: build)
        )
    }

    static func supportsControl(model: String, systemVersion: String, build: String) -> Bool {
        guard model == "Mac16,10" else { return false }
        return (systemVersion == "27.2.1" && build == "26B131") ||
            (systemVersion == "27.3.0" && build == "26C62")
    }

    private static func systemString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}

public struct SMCError: Error, CustomStringConvertible {
    public let description: String
}

public final class Hardware {
    public let identity = HardwareIdentity.current
    private var connection: FPSMCConnection = 0
    private let temperatureSampler = TemperatureSampler()

    public init() {}
    deinit { FPSMCClose(connection) }

    public func reopen() {
        FPSMCClose(connection)
        connection = 0
    }

    public func telemetry() -> Telemetry {
        let date = Date()
        let temperatures: (cpu: TemperatureReading, gpu: TemperatureReading)
        if identity.model == "Mac16,10" {
            temperatures = temperatureSampler.sample(
                now: ProcessInfo.processInfo.systemUptime, read: readFloat, reconnect: reopen
            )
        } else {
            temperatures = (.unsupported, .unsupported)
        }
        return Telemetry(
            date: date, cpuSensors: temperatures.cpu, gpuSensors: temperatures.gpu,
            fan: fan(),
            identity: identity,
            thermalState: ProcessInfo.processInfo.thermalState
        )
    }

    public func fan() -> FanReading? {
        guard let count = byte("FNum"), count > 0,
              let actual = float("F0Ac"), (0...10_000).contains(actual) else { return nil }
        return FanReading(
            actual: actual,
            target: fanTarget(), minimum: float("F0Mn"), maximum: float("F0Mx"), mode: fanMode()
        )
    }

    public func fanMode() -> UInt8? { byte("F0Md") }

    public func fanTarget() -> Double? {
        float("F0Tg").flatMap { (0...10_000).contains($0) ? $0 : nil }
    }

    public func verifyControlHardware(_ reading: FanReading) -> Bool {
        identity.verified && byte("FNum") == 1 && reading.minimum == 1000 && reading.maximum == 4900
            && reading.mode != nil && reading.target != nil
    }

    public func setMode(_ mode: UInt8) throws {
        try requireWritable()
        try check(FPSMCWriteFanMode(connection, mode), action: "风扇模式写入")
    }

    public func setTarget(_ rpm: Double) throws {
        try requireWritable()
        try check(FPSMCWriteFanTarget(connection, Float(rpm)), action: "风扇目标写入")
    }

    private func requireWritable() throws {
        guard geteuid() == 0, identity.verified, open() else {
            throw SMCError(description: "当前硬件或系统授权不支持风扇写入")
        }
    }

    private func check(_ result: CInt, action: String) throws {
        guard result == 0 else {
            throw SMCError(description: "\(action)失败 (0x\(String(UInt32(bitPattern: result), radix: 16)))")
        }
    }

    private func openStatus() -> CInt {
        guard connection == 0 else { return 0 }
        var newConnection: FPSMCConnection = 0
        let status = FPSMCOpen(&newConnection)
        if status == 0 { connection = newConnection }
        return status
    }

    private func open() -> Bool { openStatus() == 0 }

    private func float(_ key: String) -> Double? {
        try? retryAfterConnectionLoss { readFloat(key) }.get()
    }

    private func readFloat(_ key: String) -> Result<Double, TemperatureSampler.Failure> {
        let opened = openStatus()
        guard opened == 0 else { return .failure(.open(opened)) }
        var value = 0.0
        let status = FPSMCReadFloat(connection, key, &value)
        guard status == 0 else { return .failure(.read(status)) }
        return .success(value)
    }

    private func byte(_ key: String) -> UInt8? {
        try? retryAfterConnectionLoss {
            let opened = openStatus()
            guard opened == 0 else { return .failure(.open(opened)) }
            var value: UInt8 = 0
            let status = FPSMCReadByte(connection, key, &value)
            return status == 0 ? .success(value) : .failure(.read(status))
        }.get()
    }

    private func retryAfterConnectionLoss<Value>(
        _ read: () -> Result<Value, TemperatureSampler.Failure>
    ) -> Result<Value, TemperatureSampler.Failure> {
        let result = read()
        if case .failure(.read(let status)) = result {
            switch status {
            case MACH_SEND_INVALID_DEST, kIOReturnNotOpen, kIOReturnNoDevice, kIOReturnOffline, kIOReturnNotAttached:
                reopen()
                return read()
            default:
                break
            }
        }
        return result
    }
}

public actor TelemetryReader {
    private let hardware = Hardware()
    private lazy var cpuUsage = CPUUsageReader()

    public init() {}
    public func read() -> Telemetry { hardware.telemetry() }
    public func readForMonitor(usageEpoch: UInt64?) -> (reading: Telemetry, cpuPercent: Int?) {
        let reading = hardware.telemetry()
        return (reading, readCPUUsage(epoch: usageEpoch))
    }
    public func readCPUUsage(epoch: UInt64?) -> Int? { epoch.flatMap { cpuUsage.read(epoch: $0) } }
    public func readFanMode() -> UInt8? { hardware.fanMode() }
    public func reopen() { hardware.reopen() }
}
