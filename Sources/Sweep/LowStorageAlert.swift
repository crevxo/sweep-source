import Foundation

enum LowStorageAlert {
    static let gigabyte: Int64 = 1_000_000_000

    static func limitGB(_ stored: Int?) -> Int {
        guard let stored, [0, 10, 20, 40].contains(stored) else { return 20 }
        return stored
    }

    static func shouldRead(isForeground: Bool, enabled: Bool, isReading: Bool,
                           lastRead: TimeInterval?, now: TimeInterval) -> Bool {
        guard !isReading, isForeground || enabled else { return false }
        return lastRead.map { now - $0 >= (isForeground ? 10 : 600) } ?? true
    }

    static func decision(freeSpace: Int64?, limitGB: Int, recovered: Bool,
                         lastAlert: Date?, now: Date, isBusy: Bool) -> (recovered: Bool, show: Bool) {
        guard [10, 20, 40].contains(limitGB), let freeSpace, freeSpace >= 0 else {
            return (recovered, false)
        }
        let limit = Int64(limitGB) * gigabyte
        let recovered = recovered || freeSpace >= limit + 5 * gigabyte
        let ready = lastAlert.map { recovered && now.timeIntervalSince($0) >= 86_400 } ?? true
        let show = freeSpace < limit && ready && !isBusy
        return (show ? false : recovered, show)
    }
}
