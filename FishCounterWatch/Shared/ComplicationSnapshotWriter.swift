import Foundation
import FishingCore
#if os(watchOS)
import WidgetKit
#endif

/// W0 コンプリケーション用の表示値スナップショットを App Group へ書く（Watch 側）。
///
/// Watch アプリが釣行データの変化のたびに呼び、FishingCore の
/// `ComplicationDisplay` で決めた表示値を JSON 化して App Group の
/// UserDefaults へ保存し、WidgetKit へリロードを要求する（技術設計書 §3.4）。
///
/// 制約（正直な明示）: App Group が署名・プロビジョニングで実効化されて
/// いない環境では、suite への書き込みは共有されず Widget はフォールバック
/// 表示になる。書き込み自体は例外にならないため、ここでは成否を握り潰し、
/// アプリ本体の動作（カウント・記録）を妨げないことを優先する。
enum ComplicationSnapshotWriter {

    static func refresh(repository: TripRepository) {
        let active: Trip? = (try? repository.activeTrip()) ?? nil
        let activeHits = active.map { (try? repository.hits(tripID: $0.id)) ?? [] } ?? []
        let allTrips: [Trip] = (try? repository.allTrips()) ?? []
        let lastFinished: Trip? = allTrips.first { $0.state == .finished }
        let lastHits = lastFinished.map { (try? repository.hits(tripID: $0.id)) ?? [] } ?? []

        let data = ComplicationDisplay.make(
            activeTrip: active,
            activeHits: activeHits,
            lastFinishedTrip: lastFinished,
            lastFinishedHits: lastHits,
            speciesName: { id in try? repository.speciesName(id: id) }
        )
        guard let encoded = data.encodedData(),
              let defaults = UserDefaults(suiteName: ComplicationSharing.groupIdentifier)
        else { return }
        defaults.set(encoded, forKey: ComplicationSharing.snapshotKey)
        #if os(watchOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
