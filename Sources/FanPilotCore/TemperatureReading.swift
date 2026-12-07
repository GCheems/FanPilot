public struct TemperatureReading: Codable, Equatable, Sendable {
    public let hottest: Double?
    public let available: Int
    public let total: Int

    public var isPartial: Bool { available > 0 && available < total }
    var complete: Double? { available == total ? hottest : nil }

    static let unsupported = Self(hottest: nil, available: 0, total: 0)
}
