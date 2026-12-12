import Foundation
import FishingCore

/// 気象庁 潮位表テキストデータの取得とファイルキャッシュ
/// （tech-design-v1.md §4.2 / §4.3、実機フィードバック項目2で前倒し実装）。
///
/// - 取得は iPhone 側のみ。1ファイル = 1地点・1年分（約50KB）のテキストを
///   Application Support/tide-cache/ に年単位でキャッシュし、削除しない
///   （§4.3: (地点×年) テキストキャッシュは保持し続ける）。
/// - パースは FishingCore の JMATideParser に委ね、ドメイン型 TideDay を返す。
/// - 失敗は握り潰して nil を返す（呼び出し側が「取得できませんでした」と
///   正直に表示する）。捏造データへのフォールバックはしない。
enum TideService {

    /// 直近に使った観測局（GPS の無い釣行のフォールバック用。§4.2）。
    static let lastStationDefaultsKey = "tide.lastStationID"

    /// 指定地点・指定日（JST）の TideDay を返す。キャッシュ→取得の順。
    static func tideDay(stationID: String, on date: Date) async -> TideDay? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .asiaTokyo
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        guard let text = await yearText(stationID: stationID, year: year),
              let days = try? JMATideParser.parse(text) else {
            return nil
        }
        return days.first {
            $0.stationID == stationID && $0.year == year && $0.month == month && $0.day == day
        }
    }

    /// 指定地点の当日＋翌日分を先行取得してキャッシュする
    /// （§4.3 取得タイミング1・2: 釣行開始イベント受信時／アプリ起動・
    /// フォアグラウンド復帰時）。
    ///
    /// キャッシュの実体は (地点×年) テキストのため、先読み = 当日と翌日が
    /// 属する年のテキストを取得済みにすること（年跨ぎの場合は2年分）。
    /// 取得に成功したことが分かるよう、パースできることまで確認する。
    /// 失敗は握り潰す（カウントや通常操作を妨げないことが前提）。
    static func prefetchTodayAndTomorrow(stationID: String, now: Date = Date()) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .asiaTokyo
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        let years = Set([
            calendar.component(.year, from: now),
            calendar.component(.year, from: tomorrow),
        ])
        for year in years {
            guard let text = await yearText(stationID: stationID, year: year),
                  (try? JMATideParser.parse(text)) != nil else {
                continue
            }
        }
    }

    /// (地点×年) テキスト。ファイルキャッシュがあれば読み、無ければ
    /// 気象庁から取得して保存する。
    private static func yearText(stationID: String, year: Int) async -> String? {
        if let cached = readCachedYearText(stationID: stationID, year: year) {
            return cached
        }
        guard let url = JMATideURL.url(stationID: stationID, year: year) else {
            return nil
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            writeCachedYearText(text, stationID: stationID, year: year)
            return text
        } catch {
            return nil
        }
    }

    private static func cacheFileURL(stationID: String, year: Int) -> URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("tide-cache", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(stationID)_\(year).txt")
    }

    private static func readCachedYearText(stationID: String, year: Int) -> String? {
        guard let url = cacheFileURL(stationID: stationID, year: year) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private static func writeCachedYearText(_ text: String, stationID: String, year: Int) {
        guard let url = cacheFileURL(stationID: stationID, year: year) else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
