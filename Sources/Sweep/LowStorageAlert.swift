import Foundation

enum LowStorageAlert {
    static let gigabyte: Int64 = 1_000_000_000

    static let automatic = -1
    static let options = [automatic, 0, 10, 20, 40]

    static func selection(_ stored: Int?) -> Int {
        guard let stored, options.contains(stored) else { return automatic }
        return stored
    }

    /// Four percent of the startup volume, rounded to a whole decimal GB.
    static func automaticLimitGB(totalSpace: Int64) -> Int {
        guard totalSpace > 0 else { return 0 }
        return max(1, Int((Double(totalSpace) * 0.04 / Double(gigabyte)).rounded()))
    }

    static func shouldRead(isForeground: Bool, enabled: Bool, isReading: Bool,
                           lastRead: TimeInterval?, now: TimeInterval) -> Bool {
        guard !isReading, isForeground || enabled else { return false }
        return lastRead.map { now - $0 >= (isForeground ? 10 : 600) } ?? true
    }

    static func decision(freeSpace: Int64?, selection: Int, totalSpace: Int64, recovered: Bool,
                         lastAlert: Date?, now: Date, isBusy: Bool) -> (recovered: Bool, show: Bool) {
        let limitGB = selection == automatic ? automaticLimitGB(totalSpace: totalSpace) : selection
        guard options.contains(selection), limitGB > 0, let freeSpace, freeSpace >= 0 else {
            return (recovered, false)
        }
        let limit = Int64(limitGB) * gigabyte
        let recovered = recovered || freeSpace >= limit + 5 * gigabyte
        let ready = lastAlert.map { recovered && now.timeIntervalSince($0) >= 86_400 } ?? true
        let show = freeSpace < limit && ready && !isBusy
        return (show ? false : recovered, show)
    }
}
