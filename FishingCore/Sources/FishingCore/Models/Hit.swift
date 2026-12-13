import Foundation
import SwiftData

/// 1匹の記録（追記型）。技術設計書 §2.3。
///
/// Undo は「最後の Hit への論理削除」として表現する（§2.6）。
/// 総数は `isKept` によらず全件、上限の母数は `isKept` の件数。
@Model
public final class Hit {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isLogicallyDeleted: Bool = false
    public var schemaVersion: Int = 1

    /// 所属釣行（ID 参照）。
    public var tripID: UUID = UUID()
    /// 魚種マスタ参照。改名・削除に追随できるよう、名前文字列ではなく ID で保持する。
    public var speciesID: UUID = UUID()
    /// ヒット時刻（+1 を押した時刻。事後追加時はユーザーが指定した時刻）。
    public var caughtAt: Date = Date()
    /// 通常は Trip と同一だが、記録の自己完結性のため Hit 側にも保持する（§2.8）。
    public var timeZoneID: String = TimeZone.current.identifier
    /// キープ/リリース（決定事項B）。既定 true。リリース切替で false になる。
    /// リリースした魚も「上がった数」としては総数に数える。
    public var isKept: Bool = true
    /// サイズ。内部保存は常に cm。inch は表示・入力の変換のみ（設定で切替）。
    public var sizeCm: Double? = nil
    public var origin: HitOrigin = HitOrigin.watch

    /// +1 の瞬間に付いた GPS 座標（端末内のみ。共有画像・CSV・JSON 書き出し
    /// には絶対に含めない）。釣行中保持している最新 fix のスナップショットを
    /// `HitCoordinateCapture` の判定を通った場合だけ記録する。座標が無い／
    /// 古い場合は nil のままヒットを記録する（2026-12-14 追加）。
    /// 追加は lightweight migration 前提（Optional・デフォルト nil、
    /// SchemaV1 への追加のみの既存方針）。
    public var latitude: Double? = nil
    public var longitude: Double? = nil

    /// リリース扱いかどうか（`isKept` の反転。UI 表示用）。
    public var isReleased: Bool { !isKept }

    public init(
        id: UUID = UUID(),
        tripID: UUID,
        speciesID: UUID,
        caughtAt: Date = Date(),
        timeZoneID: String = TimeZone.current.identifier,
        isKept: Bool = true,
        sizeCm: Double? = nil,
        origin: HitOrigin = .watch,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.id = id
        self.createdAt = caughtAt
        self.updatedAt = caughtAt
        self.tripID = tripID
        self.speciesID = speciesID
        self.caughtAt = caughtAt
        self.timeZoneID = timeZoneID
        self.isKept = isKept
        self.sizeCm = sizeCm
        self.origin = origin
        self.latitude = latitude
        self.longitude = longitude
    }
}
