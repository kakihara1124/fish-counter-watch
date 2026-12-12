import SwiftUI

/// フォント案の切替。
///
/// 2026-12-10 にユーザーが案2（PayPay／X 参考）を正式採用したため、
/// 既定は案2。起動引数 `-FontVariant <1|2|3>` による切替は DEBUG
/// ビルドだけに残し、比較検討に使えるようにしている（Release では
/// 常に案2）。
///
/// - 案1（旧・現行）: 採用前の実装。数字は black ウェイト基調
/// - 案2（採用）: 日本語はヒラギノ角ゴシック（システム標準）を
///   前提に、見出しは太め（W8 相当＝heavy）、本文は標準、数字は
///   非 rounded の太字＋桁揃え。大小と太さのコントラストで階層を作る
/// - 案3（計器シャープ）: 数字を大きく太く（black・拡大）し字間を詰め、
///   ラベルは小さめ＋字間広めのキャップス寄りにして対比を強くする
enum PhoneFontVariant: Int, CaseIterable {
    case current = 1
    case standard = 2
    case instrument = 3

    static var active: PhoneFontVariant {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-FontVariant"),
           index + 1 < arguments.count,
           let rawValue = Int(arguments[index + 1]),
           let variant = PhoneFontVariant(rawValue: rawValue) {
            return variant
        }
        #endif
        return .standard
    }
}

/// 案ごとに変わるタイポグラフィの実値。View 側はここを参照するだけにし、
/// 案1（現行）では従来の指定と完全一致させる（見た目を変えない）。
enum PhoneType {

    private static var variant: PhoneFontVariant { PhoneFontVariant.active }

    // MARK: - 数字

    /// ホームのミラー大数字（現行 44pt / black）。
    static var heroNumber: Font {
        switch variant {
        case .current: .system(size: 44, weight: .black)
        case .standard: .system(size: 44, weight: .bold)
        case .instrument: .system(size: 50, weight: .black)
        }
    }

    static var heroNumberTracking: CGFloat {
        variant == .instrument ? -1.0 : 0
    }

    /// 分析 KPI の数字（現行 26pt / black）。
    static var kpiNumber: Font {
        switch variant {
        case .current: .system(size: 26, weight: .black)
        case .standard: .system(size: 26, weight: .bold)
        case .instrument: .system(size: 31, weight: .black)
        }
    }

    static var kpiNumberTracking: CGFloat {
        variant == .instrument ? -0.5 : 0
    }

    /// 釣行行の総匹数（現行 20pt / black）。
    static var rowNumber: Font {
        switch variant {
        case .current: .system(size: 20, weight: .black)
        case .standard: .system(size: 20, weight: .bold)
        case .instrument: .system(size: 22, weight: .black)
        }
    }

    static var rowNumberTracking: CGFloat {
        variant == .instrument ? -0.5 : 0
    }

    /// ホームの「合計 ◯匹」（現行 15pt / semibold）。
    static var totalNumber: Font {
        switch variant {
        case .current: .system(size: 15, weight: .semibold)
        case .standard: .system(size: 15, weight: .bold)
        case .instrument: .system(size: 16, weight: .black)
        }
    }

    static var totalNumberTracking: CGFloat {
        variant == .instrument ? -0.3 : 0
    }

    /// バー行・まとめ行の値（現行 13pt / semibold）。
    static var barValue: Font {
        switch variant {
        case .current: .system(size: 13, weight: .semibold)
        case .standard: .system(size: 13, weight: .bold)
        case .instrument: .system(size: 14, weight: .black)
        }
    }

    /// バー行の値に添える補助表記（例: "80%" や "3回"。現行 11pt）。
    static var barTrailing: Font {
        switch variant {
        case .current, .standard: .system(size: 11)
        case .instrument: .system(size: 10, weight: .semibold)
        }
    }

    // MARK: - 見出し

    /// ホームのカード見出し（現行 15pt / bold）。
    /// 案2は W8 相当の heavy、案3は小さめ＋字間広めのラベル調にする。
    static var cardTitle: Font {
        switch variant {
        case .current: .system(size: 15, weight: .bold)
        case .standard: .system(size: 15, weight: .heavy)
        case .instrument: .system(size: 12, weight: .bold)
        }
    }

    static var cardTitleTracking: CGFloat {
        variant == .instrument ? 1.2 : 0
    }

    /// セクション見出し（アプリ共通）。現行は List のデフォルト任せ
    /// （nil = 指定なし）。案2はカード見出し（15pt heavy）と同寸の
    /// heavy で全タブに統一し、案3は小さめ＋字間広めにする。
    /// 2026-12-12 の統一感見直しで、案2を 13pt → 15pt に引き上げ、
    /// 分析だけでなく設定・履歴・詳細の全セクション見出しを
    /// `phoneSectionHeader()` 経由に統一した（それまでは分析以外が
    /// システム既定の大きな書式で、タブを切り替えると見出しの
    /// 大きさが変わって見えた。実機フィードバックの見出し指摘）。
    static var sectionHeader: Font? {
        switch variant {
        case .current: nil
        case .standard: .system(size: 15, weight: .heavy)
        case .instrument: .system(size: 11, weight: .bold)
        }
    }

    static var sectionHeaderTracking: CGFloat {
        variant == .instrument ? 1.5 : 0
    }

    // MARK: - ラベル

    /// KPI ラベル等の小ラベル（現行 11pt / regular）。
    static var label: Font {
        switch variant {
        case .current, .standard: .system(size: 11)
        case .instrument: .system(size: 10, weight: .semibold)
        }
    }

    static var labelTracking: CGFloat {
        variant == .instrument ? 1.0 : 0
    }

    /// バー行のラベル（現行 13pt / regular）。
    static var barLabel: Font {
        switch variant {
        case .current, .standard: .system(size: 13)
        case .instrument: .system(size: 11, weight: .semibold)
        }
    }

    static var barLabelTracking: CGFloat {
        variant == .instrument ? 0.8 : 0
    }
}

/// セクション見出し用スタイル（全タブ共通）。案1（旧）では何も指定せず、
/// List のデフォルト表示をそのまま使う。
struct PhoneSectionHeaderStyle: ViewModifier {
    func body(content: Content) -> some View {
        if let font = PhoneType.sectionHeader {
            content
                .font(font)
                .tracking(PhoneType.sectionHeaderTracking)
        } else {
            content
        }
    }
}

extension View {
    func phoneSectionHeader() -> some View {
        modifier(PhoneSectionHeaderStyle())
    }
}
