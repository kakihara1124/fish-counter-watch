import Foundation
import SwiftData

/// 釣行（開始〜終了の単位）。技術設計書 §2.2。
///
/// CloudKit 互換の制約（§2.7）: 全プロパティはデフォルト値または Optional とし、
/// unique 制約は使わない（ID の一意性はアプリ層＝リポジトリ層で担保する）。
/// 場所・潮汐地点など他エンティティへの参照はリレーションではなく ID で保持する
/// （WatchConnectivity のレコード単位 upsert と相性が良いため。§3.2）。
@Model
public final class Trip {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    /// 論理削除フラグ。物理削除は v1 では行わない（§2.1）。
    /// 命名注意: `isDeleted` は NSManagedObject の同名プロパティと衝突し、
    /// SwiftData 経由の読み書きが実削除状態に化けるため、この名前を避けること。
    public var isLogicallyDeleted: Bool = false
    /// レコードが書かれたスキーマ版の記録用（移行判定自体は SwiftData の仕組みに任せる。§2.7）。
    public var schemaVersion: Int = 1

    /// 開始時刻（絶対時刻）。
    public var startedAt: Date = Date()
    /// 終了時刻。nil ＝ 進行中。
    public var endedAt: Date? = nil
    /// 開始時点のタイムゾーン識別子（例: "Asia/Tokyo"）。
    /// 日付の表示・集計はこの TZ 基準で行い、現在地 TZ で再解釈しない（§2.8）。
    public var timeZoneID: String = TimeZone.current.identifier
    public var state: TripState = TripState.active
    public var kind: TripKind = TripKind.boat

    /// 開始時 GPS 座標（端末内のみ。共有画像・CSV には出さない）。取得失敗・許可拒否時は nil。
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    /// 後付けの場所（M7b）。未設定は nil（「場所未設定」）。
    public var placeID: UUID? = nil
    /// 開始時に選んだフィールド（釣り場の種類。フィールドマスタ参照）。
    /// 未設定は nil。Place（名前つき場所）とは別概念で、後付けも可能
    /// （`TripRepository.setTripField`）。追加は lightweight migration 前提。
    public var fieldID: UUID? = nil
    /// 現在選択中の魚種（カウンター主表示の魚種）。
    ///
    /// レビュー 1-1 対応で追加（当初 §2.2 は「最後の有効 Hit から導出」する設計だったが、
    /// 切替直後・初ヒット前の再起動で選択が失われるため、切替を永続化イベントにした。
    /// 経緯は tech-design-v1.md §2.2 の変更履歴を参照）。
    /// nil は「まだ選択されていない」状態で、その場合のみ導出にフォールバックする。
    public var currentSpeciesID: UUID? = nil
    /// この釣行のキープ上限。nil ＝ 上限なし（OFF）。開始時に設定の既定値をコピーして保持する。
    public var keepLimit: Int? = nil
    /// 自由メモ（分析対象外）。
    public var memo: String = ""
    /// 当日の満干潮スナップショット。キャッシュ未取得で開始した場合は後追いで埋める（§4.3）。
    public var tideSnapshot: TideSnapshot? = nil

    public init(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        timeZoneID: String = TimeZone.current.identifier,
        kind: TripKind = .boat,
        keepLimit: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        currentSpeciesID: UUID? = nil,
        fieldID: UUID? = nil
    ) {
        self.id = id
        self.createdAt = startedAt
        self.updatedAt = startedAt
        self.startedAt = startedAt
        self.timeZoneID = timeZoneID
        self.kind = kind
        self.keepLimit = keepLimit
        self.latitude = latitude
        self.longitude = longitude
        self.currentSpeciesID = currentSpeciesID
        self.fieldID = fieldID
    }
}
