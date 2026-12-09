import Foundation

/// サイズの表示・入力単位（設定で切替。要件定義の海外展開要件）。
///
/// 内部保存は常に cm（Hit.sizeCm）。単位は表示と入力の変換にだけ使う。
/// 丸め規則はプロトタイプ準拠:
/// - inch 表示は小数1桁（cm → inch は 2.54 で割り、小数1桁に丸める）
/// - inch 入力は cm に戻す際に小数1桁に丸める
/// - cm 表示・入力はそのまま（丸めない）
public enum SizeUnit: String, Codable, Sendable, CaseIterable {
    case centimeter
    case inch

    /// 単位記号（プロトタイプの表記に合わせる）。
    public var symbol: String {
        switch self {
        case .centimeter: return "cm"
        case .inch: return "in"
        }
    }
}

public enum SizeConversion {

    public static let cmPerInch: Double = 2.54

    /// 小数1桁への丸め（四捨五入）。
    private static func roundedToTenth(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// 保存値（cm）を、選択単位での表示値に変換する。
    public static func displayValue(fromCm cm: Double, unit: SizeUnit) -> Double {
        switch unit {
        case .centimeter:
            return cm
        case .inch:
            return roundedToTenth(cm / cmPerInch)
        }
    }

    /// 入力値（選択単位）を、保存値（cm）に変換する。
    public static func cmValue(fromDisplay value: Double, unit: SizeUnit) -> Double {
        switch unit {
        case .centimeter:
            return value
        case .inch:
            return roundedToTenth(value * cmPerInch)
        }
    }

    /// 表示用文字列。例: cm なら "62cm"、inch なら "24.4in"。
    /// cm は整数なら小数部を出さない。inch は常に小数1桁。
    public static func formatted(cm: Double, unit: SizeUnit) -> String {
        let value = displayValue(fromCm: cm, unit: unit)
        switch unit {
        case .centimeter:
            if value == value.rounded() {
                return String(format: "%.0f%@", value, unit.symbol)
            }
            return String(format: "%.1f%@", value, unit.symbol)
        case .inch:
            return String(format: "%.1f%@", value, unit.symbol)
        }
    }
}
