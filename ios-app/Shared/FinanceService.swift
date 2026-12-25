// 恒指 (Yahoo chart API, best-effort — unofficial; card shows "--" if it
// breaks) + 匯率 (frankfurter.dev, ECB daily rates). Produces the HSI and FX
// TLV payload fields.
import Foundation

final class FinanceService {
    static let hsiURL = URL(
        string: "https://query1.finance.yahoo.com/v8/finance/chart/%5EHSI?interval=1d&range=2d")!
    static let fxURL = URL(
        string: "https://api.frankfurter.dev/v1/latest?base=HKD&symbols=USD,CNY,EUR,GBP,JPY")!
    private static let hsiCacheKey = "hsiSnapshot"
    private static let fxCacheKey = "fxRates"        // [code(Int): rateX10000]
    private static let hsiAtKey = "hsiFetchedAt"
    private static let fxAtKey = "fxFetchedAt"

    struct HSISnapshot: Equatable {
        var levelX100: UInt32 = 0
        var changeBp: Int16 = 0    // vs previous close, basis points
        var marketOpen: Bool = false
    }

    private(set) var hsi: HSISnapshot?
    /// pair_code (per docs/ble-protocol.md) → rate × 10000 (HKD per unit; JPY per 100)
    private(set) var fxRates: [UInt8: UInt32] = [:]
    private(set) var hsiFetchedAt: Date?
    private(set) var fxFetchedAt: Date?

    init() {
        if let d = AppGroup.defaults.dictionary(forKey: Self.hsiCacheKey) as? [String: Int] {
            hsi = HSISnapshot(levelX100: UInt32(clamping: d["l"] ?? 0),
                              changeBp: Int16(clamping: d["c"] ?? 0),
                              marketOpen: (d["o"] ?? 0) != 0)
        }
        if let d = AppGroup.defaults.dictionary(forKey: Self.fxCacheKey) as? [String: Int] {
            for (k, v) in d {
                if let code = UInt8(k) { fxRates[code] = UInt32(clamping: v) }
            }
        }
        let t1 = AppGroup.defaults.double(forKey: Self.hsiAtKey)
        if t1 > 0 { hsiFetchedAt = Date(timeIntervalSince1970: t1) }
        let t2 = AppGroup.defaults.double(forKey: Self.fxAtKey)
        if t2 > 0 { fxFetchedAt = Date(timeIntervalSince1970: t2) }
    }

    var hsiAgeMinutes: Double { hsiFetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }
    var fxAgeMinutes: Double { fxFetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    /// HKEX trading hours (HK local, approx): Mon–Fri 09:30–16:10.
    static func isMarketHours(_ date: Date = Date()) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        let wd = cal.component(.weekday, from: date)
        guard wd >= 2, wd <= 6 else { return false }
        let mins = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        return mins >= 9 * 60 + 30 && mins <= 16 * 60 + 10
    }

    @discardableResult
    func refreshHSIIfStale() async -> Bool {
        let interval: Double = Self.isMarketHours() ? 15 : 360
        guard hsiAgeMinutes > interval || hsi == nil else { return true }
        var req = URLRequest(url: Self.hsiURL)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let s = Self.parseHSI(data) else { return hsi != nil }
        hsi = s
        hsiFetchedAt = Date()
        AppGroup.defaults.set(["l": Int(s.levelX100), "c": Int(s.changeBp),
                               "o": s.marketOpen ? 1 : 0], forKey: Self.hsiCacheKey)
        AppGroup.defaults.set(hsiFetchedAt!.timeIntervalSince1970, forKey: Self.hsiAtKey)
        return true
    }

    @discardableResult
    func refreshFXIfStale() async -> Bool {
        guard fxAgeMinutes > 60 || fxRates.isEmpty else { return true }
        var req = URLRequest(url: Self.fxURL)
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let rates = Self.parseFX(data), !rates.isEmpty else { return !fxRates.isEmpty }
        fxRates = rates
        fxFetchedAt = Date()
        var store: [String: Int] = [:]
        for (k, v) in rates { store[String(k)] = Int(v) }
        AppGroup.defaults.set(store, forKey: Self.fxCacheKey)
        AppGroup.defaults.set(fxFetchedAt!.timeIntervalSince1970, forKey: Self.fxAtKey)
        return true
    }

    /// Yahoo v8 chart: chart.result[0].meta.{regularMarketPrice, chartPreviousClose}
    static func parseHSI(_ data: Data) -> HSISnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chart = root["chart"] as? [String: Any],
              let result = (chart["result"] as? [[String: Any]])?.first,
              let meta = result["meta"] as? [String: Any],
              let price = meta["regularMarketPrice"] as? Double, price > 0 else { return nil }
        let prev = (meta["chartPreviousClose"] as? Double)
            ?? (meta["previousClose"] as? Double) ?? 0
        var s = HSISnapshot()
        s.levelX100 = UInt32(clamping: Int((price * 100).rounded()))
        if prev > 0 {
            s.changeBp = Int16(clamping: Int(((price / prev - 1) * 10000).rounded()))
        }
        s.marketOpen = isMarketHours()
        return s
    }

    /// frankfurter base=HKD → invert to HKD-per-unit-foreign (JPY per 100).
    /// Pair codes: 1 USD 2 CNY 3 EUR 4 GBP 5 JPY(/100).
    static func parseFX(_ data: Data) -> [UInt8: UInt32]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rates = root["rates"] as? [String: Double] else { return nil }
        let codes: [(String, UInt8, Double)] = [
            ("USD", 1, 1), ("CNY", 2, 1), ("EUR", 3, 1), ("GBP", 4, 1), ("JPY", 5, 100),
        ]
        var out: [UInt8: UInt32] = [:]
        for (sym, code, unit) in codes {
            guard let perHKD = rates[sym], perHKD > 0 else { continue }
            let hkdPerUnit = unit / perHKD
            out[code] = UInt32(clamping: Int((hkdPerUnit * 10000).rounded()))
        }
        return out
    }
}
