import Foundation

/// 共有レポート（S5）と書き出し（CSV: S9 / JSON: 全データ書き出し）の生成。
///
/// すべて純粋関数。プライバシー規則（要件の最終チェック決定）:
/// - **GPS 座標は共有画像・CSV・JSON のいずれにも絶対に含めない。**
///   場所は「場所名」だけを出す（Trip/Place の latitude/longitude は読まない）。
/// - 予測・断定・おすすめ表現は入れない（分析の設計原則）。数値と内訳のみ。
/// - 対象は有効データのみ: 論理削除済みの Trip/Hit は除外し、削除済み Trip に
///   属する Hit と孤児 Hit も除外する（`TripRepository.allValidHits()` の規約と一致）。
///
/// CSV の列定義（技術設計書 §8 未決事項7への実装側の決定。2026-12-10）:
/// UTF-8、1ヒット1行。ゼロヒットの釣行も1行出す（釣行の存在と分母を失わないため）。
/// 列: 釣行ID, 釣行日, 開始時刻, 終了時刻, 種別, 場所名, フィールド, 魚種, ヒット時刻,
///     ヒット日時, サイズ(cm), キープ/リリース
/// フィールド列はフィールドマスタ追加（2026-12-12）に伴い場所名の直後へ追加。
/// 時刻は釣行の timeZoneID 基準のローカル時刻（ISO 8601、日時分離）。
/// ヒット日時は日跨ぎ釣行でもヒットの日付が失われないよう、ISO 8601 の
/// 完全形式（yyyy-MM-dd'T'HH:mm:ss）で別列に持つ（レビュー 中-5。2026-12-10）。
/// 座標列は設けない。
public enum DataExport {

    // MARK: - CSV

    public static let csvHeader = "釣行ID,釣行日,開始時刻,終了時刻,種別,場所名,フィールド,魚種,ヒット時刻,ヒット日時,サイズ(cm),キープ/リリース"

    /// CSV 文字列を生成する。実行側のプランゲートは `FeatureGate.canExportCSV`
    /// を呼び出し側（UI と書き出し実行の両方）で確認すること。本関数は生成のみ。
    /// `fieldName` はフィールド名リゾルバ（`placeName` と同じパターン）。
    /// 既存の呼び出し側互換のためデフォルト（常に未設定）を持つ。
    public static func csv(
        trips: [Trip],
        hits: [Hit],
        speciesName: (UUID) -> String?,
        placeName: (UUID) -> String?,
        fieldName: (UUID) -> String? = { _ in nil }
    ) -> String {
        let validTrips = trips.filter { !$0.isLogicallyDeleted }
            .sorted { $0.startedAt < $1.startedAt }
        let validTripIDs = Set(validTrips.map(\.id))
        let validHits = CatchStats.validHits(hits)
            .filter { validTripIDs.contains($0.tripID) }
            .sorted { $0.caughtAt < $1.caughtAt }
        let hitsByTrip = Dictionary(grouping: validHits, by: \.tripID)

        var lines: [String] = [csvHeader]
        for trip in validTrips {
            let tz = TimeZone(identifier: trip.timeZoneID) ?? .current
            let day = Self.formatter("yyyy-MM-dd", timeZone: tz).string(from: trip.startedAt)
            let start = Self.formatter("HH:mm:ss", timeZone: tz).string(from: trip.startedAt)
            let end = trip.endedAt.map {
                Self.formatter("HH:mm:ss", timeZone: tz).string(from: $0)
            } ?? ""
            let place = trip.placeID.flatMap { placeName($0) } ?? ""
            let field = trip.fieldID.flatMap { fieldName($0) } ?? ""
            let base = [
                trip.id.uuidString, day, start, end, trip.kind.rawValue, place, field,
            ]
            let tripHits = hitsByTrip[trip.id] ?? []
            if tripHits.isEmpty {
                lines.append(csvRow(base + ["", "", "", "", ""]))
            } else {
                for hit in tripHits {
                    let hitTime = Self.formatter("HH:mm:ss", timeZone: tz)
                        .string(from: hit.caughtAt)
                    // 日跨ぎでもヒットの日付が分かるよう完全形式も出す。
                    let hitDateTime = Self.formatter("yyyy-MM-dd'T'HH:mm:ss", timeZone: tz)
                        .string(from: hit.caughtAt)
                    let size = hit.sizeCm.map { Self.formatSize($0) } ?? ""
                    lines.append(csvRow(base + [
                        speciesName(hit.speciesID) ?? "",
                        hitTime,
                        hitDateTime,
                        size,
                        hit.isKept ? "キープ" : "リリース",
                    ]))
                }
            }
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// RFC 4180 のエスケープ: カンマ・引用符・改行を含む値は引用符で囲み、
    /// 内部の引用符は二重化する。あわせて表計算ソフトの数式インジェクション
    /// 対策として、`=` / `+` / `-` / `@` で始まるセルは `'` を前置して
    /// 数式として解釈されない形にする（レビュー 中-5。場所名・魚種名など
    /// ユーザー入力がそのままセルになるため）。
    static func csvRow(_ fields: [String]) -> String {
        fields.map { rawField in
            let field = sanitizeFormulaLeading(rawField)
            if field.contains(",") || field.contains("\"")
                || field.contains("\n") || field.contains("\r") {
                return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return field
        }.joined(separator: ",")
    }

    /// 数式として解釈されうる先頭文字を持つセルの無害化。
    static func sanitizeFormulaLeading(_ field: String) -> String {
        guard let first = field.first, "=+-@".contains(first) else { return field }
        return "'" + field
    }

    private static func formatSize(_ cm: Double) -> String {
        cm == cm.rounded() ? String(format: "%.0f", cm) : String(format: "%.1f", cm)
    }

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    // MARK: - JSON（全データ書き出し。全プラン可）

    /// 書き出しドキュメント。座標フィールドは型レベルで存在しない
    /// （Trip/Place の座標を写さないことで、混入を構造的に防ぐ）。
    public struct Document: Codable, Equatable, Sendable {
        public var exportedAt: Date
        public var trips: [TripRecord]
        public var hits: [HitRecord]
        public var species: [SpeciesRecord]
        public var places: [PlaceRecord]
        /// フィールドマスタの書き出し（2026-12-12 追加）。旧形式の JSON
        /// （このキー無し）も decode できるようデフォルト値を持つ。
        public var fields: [FieldRecord] = []
    }

    /// Trip の書き出しレコード。**座標（latitude/longitude）を除く全項目**を
    /// 含む（重大-3 対応。2026-12-10）。座標はプライバシー方針により
    /// 意図的に除外しており、型レベルでフィールド自体を持たない。
    /// `tideSnapshot` は「後から遡れないデータ」のため欠落させない。
    /// `createdAt` / `updatedAt` は復元時に LWW の基準時刻を保つために必要。
    public struct TripRecord: Codable, Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var updatedAt: Date
        public var schemaVersion: Int
        public var startedAt: Date
        public var endedAt: Date?
        public var timeZoneID: String
        public var state: TripState
        public var kind: TripKind
        public var placeID: UUID?
        /// フィールド参照（ID）と、その解決名。ID だけでは書き出し単体で
        /// 読めないため、名前も併記して復元可能な形にする（2026-12-12）。
        public var fieldID: UUID?
        public var fieldName: String?
        public var currentSpeciesID: UUID?
        public var keepLimit: Int?
        public var memo: String
        public var tideSnapshot: TideSnapshot?
    }

    /// Hit の書き出しレコード。**ヒットの座標（latitude/longitude）を除く**
    /// 全項目を含む。ヒット座標は 2026-12-14 にモデルへ追加されたが、
    /// プライバシー方針により Trip/Place の座標と同じく意図的に除外し、
    /// 型レベルでフィールド自体を持たない（T-88/T-106 の方針を維持。
    /// 担保は HitLocationTests の書き出し除外テスト）。
    public struct HitRecord: Codable, Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var updatedAt: Date
        public var schemaVersion: Int
        public var tripID: UUID
        public var speciesID: UUID
        public var caughtAt: Date
        public var timeZoneID: String
        public var isKept: Bool
        public var sizeCm: Double?
        public var origin: HitOrigin
    }

    /// Species の書き出しレコード。座標を除く全項目を含む。
    /// `regionPresetID` はプリセット由来の判別を復元時に失わないために必要
    /// （重大-3 対応）。
    public struct SpeciesRecord: Codable, Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var updatedAt: Date
        public var schemaVersion: Int
        public var name: String
        public var sortOrder: Int
        public var regionPresetID: String?
        public var isDeleted: Bool
    }

    /// Field の書き出しレコード。モデルの全項目を含む（座標は存在しない）。
    /// `presetID` / `kind` はプリセット由来の判別と種別マッピングを
    /// 復元時に失わないために必要（SpeciesRecord と同じ考え方）。
    public struct FieldRecord: Codable, Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var updatedAt: Date
        public var schemaVersion: Int
        public var name: String
        public var sortOrder: Int
        public var presetID: String?
        public var kind: TripKind?
        public var isDeleted: Bool
    }

    /// Place の書き出しレコード。**座標を除く全項目**を含む
    /// （座標は TripRecord と同じく意図的に除外）。
    public struct PlaceRecord: Codable, Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var updatedAt: Date
        public var schemaVersion: Int
        public var name: String
        public var isDeleted: Bool
    }

    /// JSON データを生成する。`species` / `places` / `fields` は呼び出し側が
    /// 渡した集合をそのまま写す（削除済みでも Hit が参照する魚種の名前や
    /// Trip が参照するフィールド名を復元できるよう、`isDeleted` フラグ付きで
    /// 含める）。Trip/Hit は有効分のみに絞る。`fields` は既存の呼び出し側
    /// 互換のためデフォルト（空）を持つ。
    public static func jsonData(
        trips: [Trip],
        hits: [Hit],
        species: [Species],
        places: [Place],
        fields: [Field] = [],
        exportedAt: Date = Date()
    ) throws -> Data {
        let validTrips = trips.filter { !$0.isLogicallyDeleted }
            .sorted { $0.startedAt < $1.startedAt }
        let validTripIDs = Set(validTrips.map(\.id))
        let validHits = CatchStats.validHits(hits)
            .filter { validTripIDs.contains($0.tripID) }
            .sorted { $0.caughtAt < $1.caughtAt }

        let fieldNameByID = Dictionary(fields.map { ($0.id, $0.name) },
                                       uniquingKeysWith: { first, _ in first })
        let document = Document(
            exportedAt: exportedAt,
            trips: validTrips.map {
                TripRecord(
                    id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                    schemaVersion: $0.schemaVersion,
                    startedAt: $0.startedAt, endedAt: $0.endedAt,
                    timeZoneID: $0.timeZoneID, state: $0.state, kind: $0.kind,
                    placeID: $0.placeID,
                    fieldID: $0.fieldID,
                    fieldName: $0.fieldID.flatMap { fieldNameByID[$0] },
                    currentSpeciesID: $0.currentSpeciesID,
                    keepLimit: $0.keepLimit, memo: $0.memo,
                    tideSnapshot: $0.tideSnapshot
                )
            },
            hits: validHits.map {
                HitRecord(
                    id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                    schemaVersion: $0.schemaVersion,
                    tripID: $0.tripID, speciesID: $0.speciesID,
                    caughtAt: $0.caughtAt, timeZoneID: $0.timeZoneID,
                    isKept: $0.isKept, sizeCm: $0.sizeCm, origin: $0.origin
                )
            },
            species: species.map {
                SpeciesRecord(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                              schemaVersion: $0.schemaVersion,
                              name: $0.name, sortOrder: $0.sortOrder,
                              regionPresetID: $0.regionPresetID,
                              isDeleted: $0.isLogicallyDeleted)
            },
            places: places.map {
                PlaceRecord(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                            schemaVersion: $0.schemaVersion,
                            name: $0.name, isDeleted: $0.isLogicallyDeleted)
            },
            fields: fields.map {
                FieldRecord(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                            schemaVersion: $0.schemaVersion,
                            name: $0.name, sortOrder: $0.sortOrder,
                            presetID: $0.presetID, kind: $0.kind,
                            isDeleted: $0.isLogicallyDeleted)
            }
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }
}

/// 釣果共有レポートの表示データ（S5）。画像生成はアプリ側（SwiftUI）の責務で、
/// ここは「何を載せるか」の決定だけを行う。
///
/// 載せるもの: 日付、場所名（付けられていれば。座標ではない）、総数、
/// 魚種別内訳、キープ／リリース数。予測・断定表現は入れない。
public struct ShareReportData: Equatable, Sendable {
    /// 釣行日（釣行の timeZoneID 基準）。
    public var dateText: String
    /// 場所名。未設定は nil（画像には出さない）。
    public var placeName: String?
    public var totalCount: Int
    public var keptCount: Int
    public var releasedCount: Int
    /// 魚種別内訳（数の多い順、同数は名前順）。
    public var breakdown: [(name: String, count: Int)]

    public static func == (lhs: ShareReportData, rhs: ShareReportData) -> Bool {
        lhs.dateText == rhs.dateText && lhs.placeName == rhs.placeName
            && lhs.totalCount == rhs.totalCount && lhs.keptCount == rhs.keptCount
            && lhs.releasedCount == rhs.releasedCount
            && lhs.breakdown.map { "\($0.name):\($0.count)" }
                == rhs.breakdown.map { "\($0.name):\($0.count)" }
    }

    public static func make(
        trip: Trip,
        hits: [Hit],
        speciesName: (UUID) -> String?,
        placeName: String?
    ) -> ShareReportData {
        let valid = CatchStats.validHits(hits).filter { $0.tripID == trip.id }
        let tz = TimeZone(identifier: trip.timeZoneID) ?? .current
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.timeZone = tz
        formatter.dateFormat = "yyyy年M月d日"
        let breakdown = CatchStats.countBySpecies(valid)
            .map { (name: speciesName($0.key) ?? "不明", count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        return ShareReportData(
            dateText: formatter.string(from: trip.startedAt),
            placeName: placeName,
            totalCount: valid.count,
            keptCount: CatchStats.keptCount(valid),
            releasedCount: CatchStats.releasedCount(valid),
            breakdown: breakdown
        )
    }
}
