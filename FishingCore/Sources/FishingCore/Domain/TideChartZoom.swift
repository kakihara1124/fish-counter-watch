import Foundation

/// タイドグラフ拡大表示のズーム計算（純粋関数）。
///
/// 拡大表示（項目31）の表示ウィンドウ（開始時刻＋表示幅）を、ピンチ操作の
/// 倍率から計算する。View 側は状態としてウィンドウを持つだけで、クランプ
/// （拡大しすぎ・縮小しすぎ・範囲外へのはみ出し防止）はここで担保する。
///
/// 仕様:
/// - 表示幅の下限は `minimumVisibleLength`（1時間）。ヒットの密集部分を
///   詳しく見る用途には十分で、毎時潮位の点間隔（1時間）を下回らない。
/// - 表示幅の上限は範囲全体。これより広く（全体より小さく）はしない。
/// - 初期ウィンドウは範囲の末尾側に寄せる（ビルド122までの拡大表示が
///   末尾側を表示していた挙動の踏襲。直近のヒットが見える側を初期表示にする）。
/// - ピンチの中心（アンカー）のウィンドウ内での相対位置は操作後も保たれる。
public enum TideChartZoom {

    /// 表示幅の下限（秒）。
    public static let minimumVisibleLength: TimeInterval = 3600

    /// 表示ウィンドウ（開始時刻と幅）。
    public struct Window: Equatable {
        public var start: Date
        public var length: TimeInterval

        public init(start: Date, length: TimeInterval) {
            self.start = start
            self.length = length
        }

        /// ウィンドウの終了時刻（start + length）。
        public var end: Date { start.addingTimeInterval(length) }
        /// ウィンドウの中央時刻。
        public var center: Date { start.addingTimeInterval(length / 2) }
    }

    /// 表示幅を [下限, 範囲全体] に収める。範囲自体が下限より短い場合は
    /// 範囲全体しかあり得ないため範囲全体を返す。
    public static func clampedLength(
        _ length: TimeInterval, rangeLength: TimeInterval
    ) -> TimeInterval {
        guard rangeLength > 0 else { return 0 }
        let lower = min(minimumVisibleLength, rangeLength)
        return min(max(length, lower), rangeLength)
    }

    /// 開始時刻と幅の組を、範囲からはみ出さないウィンドウに収める。
    public static func clampedWindow(
        start: Date, length: TimeInterval,
        rangeStart: Date, rangeLength: TimeInterval
    ) -> Window {
        let length = clampedLength(length, rangeLength: rangeLength)
        let latestStart = rangeStart.addingTimeInterval(
            max(rangeLength - length, 0))
        let start = min(max(start, rangeStart), latestStart)
        return Window(start: start, length: length)
    }

    /// 初期ウィンドウ。幅は `initialLength` をクランプし、位置は範囲の
    /// 末尾側に寄せる。
    public static func initialWindow(
        rangeStart: Date, rangeLength: TimeInterval, initialLength: TimeInterval
    ) -> Window {
        let length = clampedLength(initialLength, rangeLength: rangeLength)
        return clampedWindow(
            start: rangeStart.addingTimeInterval(rangeLength - length),
            length: length,
            rangeStart: rangeStart, rangeLength: rangeLength)
    }

    /// X 軸の目盛り単位。
    public enum AxisStrideUnit: Equatable {
        case hour
        case minute
    }

    /// X 軸の目盛り刻み（単位と間引き数）。
    public struct AxisStride: Equatable {
        public var unit: AxisStrideUnit
        public var count: Int

        public init(unit: AxisStrideUnit, count: Int) {
            self.unit = unit
            self.count = count
        }
    }

    /// 表示幅に応じた X 軸の目盛り刻み。拡大するほど細かくし、拡大先でも
    /// 時刻の目安が失われないようにする（レビュー中-1）。全体表示
    /// （24時間超）では従来通り6時間刻み。
    public static func axisStride(visibleLength: TimeInterval) -> AxisStride {
        switch visibleLength {
        case let length where length > 12 * 3600:
            return AxisStride(unit: .hour, count: 6)
        case let length where length > 6 * 3600:
            return AxisStride(unit: .hour, count: 3)
        case let length where length > 2 * 3600:
            return AxisStride(unit: .hour, count: 1)
        case let length where length > 3600:
            return AxisStride(unit: .minute, count: 30)
        default:
            return AxisStride(unit: .minute, count: 15)
        }
    }

    /// ピンチ操作後のウィンドウ。
    ///
    /// - Parameters:
    ///   - base: ジェスチャ開始時点のウィンドウ（倍率はこの幅に対してかかる）。
    ///   - magnification: ピンチの倍率。1より大で拡大（表示幅が縮む）、
    ///     1より小で縮小（表示幅が広がる）。MagnifyGesture の値そのまま。
    ///   - anchor: 拡大・縮小の中心にする時刻。この時刻のウィンドウ内での
    ///     相対位置（割合）が操作後も保たれる。ウィンドウ外の時刻は端に丸める。
    public static func pinchedWindow(
        rangeStart: Date, rangeLength: TimeInterval,
        base: Window, magnification: Double, anchor: Date
    ) -> Window {
        guard magnification > 0, base.length > 0 else {
            return clampedWindow(
                start: base.start, length: base.length,
                rangeStart: rangeStart, rangeLength: rangeLength)
        }
        let newLength = clampedLength(
            base.length / magnification, rangeLength: rangeLength)
        let fraction = min(
            max(anchor.timeIntervalSince(base.start) / base.length, 0), 1)
        let start = anchor.addingTimeInterval(-fraction * newLength)
        return clampedWindow(
            start: start, length: newLength,
            rangeStart: rangeStart, rangeLength: rangeLength)
    }

    /// ドラッグ（パン）操作後のウィンドウ（項目35）。
    ///
    /// Charts 内蔵スクロールを廃止し、パンを View 側の DragGesture で
    /// 自前実装するための変換。表示幅は変えず、開始時刻だけをずらす。
    ///
    /// - Parameters:
    ///   - base: 変換の基準ウィンドウ（View 側はイベント毎に現在の
    ///     ウィンドウを渡し、移動量の差分を積み上げる使い方もできる）。
    ///   - translationX: 指の水平移動量（ポイント、右が正）。
    ///     指を右へドラッグするとコンテンツが指に付いて右へ動き、
    ///     より早い時刻が見える（ウィンドウ開始が早まる）。Charts 内蔵
    ///     スクロールと同じ向き。
    ///   - plotWidth: プロット領域の幅（ポイント）。0 以下では変換
    ///     できないため、基準ウィンドウをクランプして返す。
    public static func pannedWindow(
        rangeStart: Date, rangeLength: TimeInterval,
        base: Window, translationX: Double, plotWidth: Double
    ) -> Window {
        guard plotWidth > 0, base.length > 0, translationX.isFinite else {
            return clampedWindow(
                start: base.start, length: base.length,
                rangeStart: rangeStart, rangeLength: rangeLength)
        }
        // プロット幅いっぱいのドラッグで表示幅分だけ時刻がずれる。
        // 右ドラッグ（正）で開始が早まるので符号は負。
        let shift = -translationX / plotWidth * base.length
        return clampedWindow(
            start: base.start.addingTimeInterval(shift), length: base.length,
            rangeStart: rangeStart, rangeLength: rangeLength)
    }

    /// 1イベント分のパン移動量として妥当な上限（ポイント）。
    ///
    /// ジェスチャイベントは表示リフレッシュ間隔で届くため、通常の
    /// 指の動きでは1イベントの移動量は数十ptを超えない。これを超える
    /// 差分は、ジェスチャのキャンセルで前回の最終 translation が残った
    /// 場合や、ピンチ→パンの受け渡しで translation の基準が切り替わった
    /// 場合の「不連続」とみなす（項目35レビュー中-1／中-2(b)）。
    public static let maximumPanDeltaPerEvent: Double = 100

    /// パンのイベント毎差分（項目35レビュー中-1）。
    ///
    /// DragGesture の translation はジェスチャ開始時点からの累積値で、
    /// View 側は前回イベントの値との差分を現在のウィンドウへ積み上げる。
    /// 前回値がジェスチャのキャンセル等で残存すると、次のジェスチャの
    /// 初回イベントで大きな偽の差分が生じ、表示がジャンプする。
    /// そのため次の場合は差分を 0 とし、呼び出し側が前回値を今回の値で
    /// 更新することで、次イベントから正常に追従させる。
    ///
    /// - 前回値がない（ジェスチャの初回イベント。開始直後の
    ///   minimumDistance 分＝約10ptの追従遅れと引き換えに、残存状態の
    ///   有無によらず初回ジャンプが起きない）。
    /// - translation／前回値が非有限（NaN・無限大）。
    /// - 差分の絶対値が `maximumPanDeltaPerEvent` を超える（不連続）。
    public static func panDelta(
        translationX: Double, lastTranslationX: Double?
    ) -> Double {
        guard translationX.isFinite,
              let lastTranslationX, lastTranslationX.isFinite
        else { return 0 }
        let delta = translationX - lastTranslationX
        guard delta.isFinite, abs(delta) <= maximumPanDeltaPerEvent
        else { return 0 }
        return delta
    }
}
