import Foundation

/// 同期用のレコードスナップショット（DTO）。
///
/// WatchConnectivity では SwiftData の `@Model` を直接送れないため、
/// レコード単位の Codable な写しを送る（技術設計書 §3.2）。
/// イベントは「差分配列」ではなく **レコード全体の upsert** とし、
/// 受信側は `id` で引き、`updatedAt` の最終更新優先で適用する。
///
/// DTO はモデルの全フィールドを写す。フィールドを追加するときは
/// モデル・DTO・変換の3点をセットで更新すること。

// MARK: - Trip

public struct TripDTO: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var isLogicallyDeleted: Bool
    public var schemaVersion: Int
    public var startedAt: Date
    public var endedAt: Date?
    public var timeZoneID: String
    public var state: TripState
    public var kind: TripKind
    public var latitude: Double?
    public var longitude: Double?
    public var placeID: UUID?
    /// `placeID` の割り当て／解除時刻（項目30: placeID のフィールド単位
    /// 最終更新優先用）。Optional のため、このキーを含まない旧形式 JSON も
    /// 合成 Codable の decodeIfPresent でそのまま decode できる。
    public var placeAssignedAt: Date?
    /// 開始時に選んだフィールド（釣り場の種類）。Optional のため、
    /// このキーを含まない旧形式 JSON も合成 Codable の decodeIfPresent で
    /// そのまま decode できる（テストで担保）。
    public var fieldID: UUID?
    public var keepLimit: Int?
    public var memo: String
    public var tideSnapshot: TideSnapshot?
    public var currentSpeciesID: UUID?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool,
        schemaVersion: Int,
        startedAt: Date,
        endedAt: Date?,
        timeZoneID: String,
        state: TripState,
        kind: TripKind,
        latitude: Double?,
        longitude: Double?,
        placeID: UUID?,
        keepLimit: Int?,
        memo: String,
        tideSnapshot: TideSnapshot?,
        currentSpeciesID: UUID? = nil,
        fieldID: UUID? = nil,
        placeAssignedAt: Date? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLogicallyDeleted = isDeleted
        self.schemaVersion = schemaVersion
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.timeZoneID = timeZoneID
        self.state = state
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.placeID = placeID
        self.placeAssignedAt = placeAssignedAt
        self.fieldID = fieldID
        self.keepLimit = keepLimit
        self.memo = memo
        self.tideSnapshot = tideSnapshot
        self.currentSpeciesID = currentSpeciesID
    }

    public init(_ trip: Trip) {
        self.init(
            id: trip.id,
            createdAt: trip.createdAt,
            updatedAt: trip.updatedAt,
            isDeleted: trip.isLogicallyDeleted,
            schemaVersion: trip.schemaVersion,
            startedAt: trip.startedAt,
            endedAt: trip.endedAt,
            timeZoneID: trip.timeZoneID,
            state: trip.state,
            kind: trip.kind,
            latitude: trip.latitude,
            longitude: trip.longitude,
            placeID: trip.placeID,
            keepLimit: trip.keepLimit,
            memo: trip.memo,
            tideSnapshot: trip.tideSnapshot,
            currentSpeciesID: trip.currentSpeciesID,
            fieldID: trip.fieldID,
            placeAssignedAt: trip.placeAssignedAt
        )
    }

    /// 新規レコードとしてモデルを生成する（受信側の insert 用）。
    public func makeModel() -> Trip {
        let trip = Trip(
            id: id,
            startedAt: startedAt,
            timeZoneID: timeZoneID,
            kind: kind,
            keepLimit: keepLimit,
            latitude: latitude,
            longitude: longitude,
            currentSpeciesID: currentSpeciesID,
            fieldID: fieldID
        )
        apply(to: trip)
        return trip
    }

    /// 既存モデルへ内容を写す（受信側の update 用）。`id` は写さない。
    public func apply(to trip: Trip) {
        trip.createdAt = createdAt
        trip.updatedAt = updatedAt
        trip.isLogicallyDeleted = isLogicallyDeleted
        trip.schemaVersion = schemaVersion
        trip.startedAt = startedAt
        trip.endedAt = endedAt
        trip.timeZoneID = timeZoneID
        trip.state = state
        trip.kind = kind
        trip.latitude = latitude
        trip.longitude = longitude
        trip.placeID = placeID
        trip.placeAssignedAt = placeAssignedAt
        trip.fieldID = fieldID
        trip.keepLimit = keepLimit
        trip.memo = memo
        trip.tideSnapshot = tideSnapshot
        trip.currentSpeciesID = currentSpeciesID
    }
}

// MARK: - Hit

public struct HitDTO: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var isLogicallyDeleted: Bool
    public var schemaVersion: Int
    public var tripID: UUID
    public var speciesID: UUID
    public var caughtAt: Date
    public var timeZoneID: String
    public var isKept: Bool
    public var sizeCm: Double?
    public var origin: HitOrigin
    /// +1 の瞬間に付いた GPS 座標（2026-12-14 追加）。デバイス間同期でのみ
    /// 運ぶ（iPhone 側の履歴詳細の地図表示用）。Optional のため、このキーを
    /// 含まない旧形式 JSON も合成 Codable の decodeIfPresent でそのまま
    /// decode できる（TripDTO.placeAssignedAt と同じ流儀。テストで担保）。
    /// JSON 全データ書き出し（DataExport）には含めない。
    public var latitude: Double?
    public var longitude: Double?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool,
        schemaVersion: Int,
        tripID: UUID,
        speciesID: UUID,
        caughtAt: Date,
        timeZoneID: String,
        isKept: Bool,
        sizeCm: Double?,
        origin: HitOrigin,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLogicallyDeleted = isDeleted
        self.schemaVersion = schemaVersion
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

    public init(_ hit: Hit) {
        self.init(
            id: hit.id,
            createdAt: hit.createdAt,
            updatedAt: hit.updatedAt,
            isDeleted: hit.isLogicallyDeleted,
            schemaVersion: hit.schemaVersion,
            tripID: hit.tripID,
            speciesID: hit.speciesID,
            caughtAt: hit.caughtAt,
            timeZoneID: hit.timeZoneID,
            isKept: hit.isKept,
            sizeCm: hit.sizeCm,
            origin: hit.origin,
            latitude: hit.latitude,
            longitude: hit.longitude
        )
    }

    public func makeModel() -> Hit {
        let hit = Hit(
            id: id,
            tripID: tripID,
            speciesID: speciesID,
            caughtAt: caughtAt,
            timeZoneID: timeZoneID,
            isKept: isKept,
            sizeCm: sizeCm,
            origin: origin,
            latitude: latitude,
            longitude: longitude
        )
        apply(to: hit)
        return hit
    }

    public func apply(to hit: Hit) {
        hit.createdAt = createdAt
        hit.updatedAt = updatedAt
        hit.isLogicallyDeleted = isLogicallyDeleted
        hit.schemaVersion = schemaVersion
        hit.tripID = tripID
        hit.speciesID = speciesID
        hit.caughtAt = caughtAt
        hit.timeZoneID = timeZoneID
        hit.isKept = isKept
        hit.sizeCm = sizeCm
        hit.origin = origin
        hit.latitude = latitude
        hit.longitude = longitude
    }
}

// MARK: - Species

public struct SpeciesDTO: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var isLogicallyDeleted: Bool
    public var schemaVersion: Int
    public var name: String
    public var sortOrder: Int
    public var regionPresetID: String?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool,
        schemaVersion: Int,
        name: String,
        sortOrder: Int,
        regionPresetID: String?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLogicallyDeleted = isDeleted
        self.schemaVersion = schemaVersion
        self.name = name
        self.sortOrder = sortOrder
        self.regionPresetID = regionPresetID
    }

    public init(_ species: Species) {
        self.init(
            id: species.id,
            createdAt: species.createdAt,
            updatedAt: species.updatedAt,
            isDeleted: species.isLogicallyDeleted,
            schemaVersion: species.schemaVersion,
            name: species.name,
            sortOrder: species.sortOrder,
            regionPresetID: species.regionPresetID
        )
    }

    public func makeModel() -> Species {
        let species = Species(id: id, name: name, sortOrder: sortOrder, regionPresetID: regionPresetID)
        apply(to: species)
        return species
    }

    public func apply(to species: Species) {
        species.createdAt = createdAt
        species.updatedAt = updatedAt
        species.isLogicallyDeleted = isLogicallyDeleted
        species.schemaVersion = schemaVersion
        species.name = name
        species.sortOrder = sortOrder
        species.regionPresetID = regionPresetID
    }
}

// MARK: - Field

public struct FieldDTO: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var isLogicallyDeleted: Bool
    public var schemaVersion: Int
    public var name: String
    public var sortOrder: Int
    public var presetID: String?
    /// 潮分析用の種別マッピング。ユーザー追加のフィールドは nil。
    public var kind: TripKind?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool,
        schemaVersion: Int,
        name: String,
        sortOrder: Int,
        presetID: String?,
        kind: TripKind? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLogicallyDeleted = isDeleted
        self.schemaVersion = schemaVersion
        self.name = name
        self.sortOrder = sortOrder
        self.presetID = presetID
        self.kind = kind
    }

    public init(_ field: Field) {
        self.init(
            id: field.id,
            createdAt: field.createdAt,
            updatedAt: field.updatedAt,
            isDeleted: field.isLogicallyDeleted,
            schemaVersion: field.schemaVersion,
            name: field.name,
            sortOrder: field.sortOrder,
            presetID: field.presetID,
            kind: field.kind
        )
    }

    public func makeModel() -> Field {
        let field = Field(id: id, name: name, sortOrder: sortOrder, presetID: presetID, kind: kind)
        apply(to: field)
        return field
    }

    public func apply(to field: Field) {
        field.createdAt = createdAt
        field.updatedAt = updatedAt
        field.isLogicallyDeleted = isLogicallyDeleted
        field.schemaVersion = schemaVersion
        field.name = name
        field.sortOrder = sortOrder
        field.presetID = presetID
        field.kind = kind
    }
}

// MARK: - Place

public struct PlaceDTO: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var isLogicallyDeleted: Bool
    public var schemaVersion: Int
    public var name: String
    public var latitude: Double?
    public var longitude: Double?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool,
        schemaVersion: Int,
        name: String,
        latitude: Double?,
        longitude: Double?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isLogicallyDeleted = isDeleted
        self.schemaVersion = schemaVersion
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    public init(_ place: Place) {
        self.init(
            id: place.id,
            createdAt: place.createdAt,
            updatedAt: place.updatedAt,
            isDeleted: place.isLogicallyDeleted,
            schemaVersion: place.schemaVersion,
            name: place.name,
            latitude: place.latitude,
            longitude: place.longitude
        )
    }

    public func makeModel() -> Place {
        let place = Place(id: id, name: name, latitude: latitude, longitude: longitude)
        apply(to: place)
        return place
    }

    public func apply(to place: Place) {
        place.createdAt = createdAt
        place.updatedAt = updatedAt
        place.isLogicallyDeleted = isLogicallyDeleted
        place.schemaVersion = schemaVersion
        place.name = name
        place.latitude = latitude
        place.longitude = longitude
    }
}
