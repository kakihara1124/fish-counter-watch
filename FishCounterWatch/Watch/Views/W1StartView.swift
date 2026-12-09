import SwiftUI

/// W1 釣行開始。
///
/// 要素は「本命魚種ボタン／キープ上限の行／開始ボタン」の3つだけを、
/// 画面中央に縦に集約する（承認済みプロトタイプの確定レイアウト。
/// 前回サマリーや潮まわり等の埋め草カードは入れない）。
struct W1StartView: View {
    @Bindable var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        VStack(spacing: 12) {
            Spacer()

            // 本命魚種（ボタン1個。タップで全魚種リスト W1B を開く）
            VStack(alignment: .leading, spacing: 6) {
                Text("本命魚種")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSub)
                Button {
                    session.goToStartSpecies()
                } label: {
                    HStack {
                        Text(session.name(for: session.selectedSpeciesID))
                            .font(.system(size: 19, weight: .heavy))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(palette.accent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(palette.actionBright, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }

            // キープ上限（OFF 既定。ステッパーは OFF でも効き、触ると自動 ON）
            HStack(spacing: 6) {
                Text("キープ上限")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSub)
                Spacer()
                HStack(spacing: 5) {
                    stepperButton("−", palette: palette) { session.stepLimit(-1) }
                    Text("\(session.limitValue)匹")
                        .font(.system(size: 13, weight: .heavy))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                        .frame(minWidth: 38)
                    stepperButton("＋", palette: palette) { session.stepLimit(1) }
                }
                Toggle("", isOn: $session.limitEnabled)
                    .labelsHidden()
                    .tint(palette.actionBright)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))

            // 開始
            Button {
                session.startTrip()
            } label: {
                Text("釣行スタート")
                    .font(.system(size: 18, weight: .black))
                    .foregroundStyle(palette.actionText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(session.selectedSpeciesID == nil)

            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }

    private func stepperButton(
        _ label: String,
        palette: WatchPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 22, height: 22)
                .background(palette.stepperFill, in: Circle())
        }
        .buttonStyle(.plain)
    }
}
