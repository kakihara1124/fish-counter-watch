import SwiftUI

/// W2 カウンター（主画面）。
///
/// - 主表示は「現在の魚種」の数（特大・96pt 級）。魚種ごとに 0 から数える
/// - 総数は小さく補助表示する
/// - +1 ボタンは画面のほぼ全面。ボタン自体に背景は持たせず、状態色は
///   画面全体の背景（単色）にする（通常=深い銀青／接近=琥珀／到達=赤）。
///   2026-12-10 は放射グラデーションで「溶け込ませて」いたが、
///   2026-12-12 の E案（光らせない）で単色に発展させた。見ないで
///   押せることが最優先
/// - リリースボタンは常時出す（上限の有無に依存しない）。押すと
///   「リリースとして +1」され、総数は増えるがキープ数は増えない
///   （2026-12-12 仕様変更。進捗バー・上限ラベル・W5 は従来どおり
///   上限あり釣行のみ）
/// - W5（上限アラート）はこの画面の上に重ねる
struct W2CounterView: View {
    var session: WatchSessionModel

    /// +1 のたびに数字を軽く拡大して戻す（プロトタイプの pop。波紋は付けない）。
    @State private var countScale: CGFloat = 1

    var body: some View {
        let palette = session.palette
        ZStack {
            // 状態色は +1 ボタンの矩形背景ではなく、W2 全体の背景として
            // 単色で敷く（グラデーション・発光は使わない。E案・原則1）。
            palette.plusOneBackground(status: session.limitStatus)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // 魚種名＋上限の状態＋夜間切替（項目32: 釣行中も切替可能に）。
                // 切替ボタンはレイアウト内のヘッダー行の右端に置く。
                // オーバーレイ配置は項目16/20の重なりバグの教訓から使わない。
                // +1 ボタン（下の全面ボタン）とは別要素なのでタップ領域は
                // 競合しない。挙動は W1 と同じ3状態サイクル。
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.name(for: session.currentSpeciesID))
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let limitLabel {
                        Text(limitLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSub)
                            // 長い魚種名と併記されても折り返してヘッダーが
                            // 伸びないようにする（レビュー中-4）。
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    // W1 と同じゲート: 夜間モードが使えないプランでは出さない。
                    if session.canUseNightMode {
                        Button {
                            session.cycleNightMode()
                        } label: {
                            Image(systemName: session.isNight ? "moon.fill" : "sun.max.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(
                                    session.isNight ? palette.accent : palette.actionBright)
                                .frame(width: 34, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            session.hasNightOverride
                                ? (session.isNight ? "夜間モードで固定中。タップで切替" : "通常モードで固定中。タップで切替")
                                : (session.isNight ? "夜間モード（設定どおり）。タップで切替" : "通常モード（設定どおり）。タップで切替")
                        )
                        .accessibilityIdentifier("counter-night-mode-toggle")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)

                // +1 本体（画面のほぼ全面がボタン）
                Button {
                    session.addOne()
                } label: {
                    VStack(spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(session.currentCount)")
                                .font(.system(size: 96, weight: .black))
                                .monospacedDigit()
                                .foregroundStyle(palette.count)
                                .scaleEffect(countScale)
                            Text("匹")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textSub)
                        }
                        Text("合計 \(session.totalCount) 匹")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSub)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlusOneButtonStyle())
                .onChange(of: session.currentCount) { _, _ in
                    // カウントが増えたら数字を一瞬だけ膨らませて戻す。
                    // Undo で減った場合も同じ動きでよい（変化の可視化が目的）。
                    countScale = 1.15
                    withAnimation(.easeOut(duration: 0.22)) {
                        countScale = 1
                    }
                }

                // 上限の進捗（キープ数基準。上限 ON の釣行のみ）。
                // 画面端まで届く直線ではなく、左右に余白を持たせた丸いバーにする。
                if session.hasLimit {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(palette.progressTrack)
                            Capsule()
                                .fill(palette.progressColor(status: session.limitStatus))
                                .frame(width: proxy.size.width * session.limitProgress)
                        }
                    }
                    .frame(height: 5)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 3)
                }

                // 下段ボタン（戻す／リリース／魚種／終了。常時4ボタン）
                HStack(spacing: 6) {
                    barButton("戻す", fill: palette.undoFill, text: palette.warn, palette: palette) {
                        session.undo()
                    }
                    barButton("リリース", fill: palette.pillFill, text: palette.pillText, palette: palette) {
                        session.addRelease()
                    }
                    barButton("魚種", fill: palette.pillFill, text: palette.pillText, palette: palette) {
                        session.goToSwitchSpecies()
                    }
                    barButton("終了", fill: palette.pillFill, text: palette.pillText, palette: palette) {
                        session.goToFinish()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 節目・Undo の一瞬表示
            if let message = session.flashMessage {
                VStack {
                    Text(message)
                        .font(.system(size: 16, weight: .black))
                        .foregroundStyle(palette.onWarnText)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(palette.warn, in: Capsule())
                        .padding(.top, 30)
                    Spacer()
                }
                .transition(.opacity)
            }

            // W5 上限アラート（重ねて表示）
            if session.hasLimit && session.showLimitAlert {
                W5LimitAlertView(session: session)
            }
        }
        .animation(.easeOut(duration: 0.2), value: session.flashMessage)
    }

    /// 右上の上限表示（上限あり釣行のキープ数／上限到達）。
    /// 上限なし釣行では「上限OFF」も含め何も表示しない。
    private var limitLabel: String? {
        guard let limit = session.trip?.keepLimit else { return nil }
        if session.limitStatus == .reached { return "上限到達" }
        return "キープ \(session.keptCount)/\(limit) 匹"
    }

    private func barButton(
        _ label: String,
        fill: Color,
        text: Color,
        palette: WatchPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                // 下段は常時4ボタンで幅が狭く、「リリース」が縦に
                // 折り返す崩れがあった。意味・配置は変えず、1行固定＋
                // 最小縮小で実寸でも破綻させない。最小縮小率は 0.6 まで
                // 許す（レビュー 中-2 対応: 41mm の静的概算では 0.7 直前
                // まで縮む計算のため、切り捨て側ではなく縮小側へ安全
                // マージンを取る。実測は CI 復旧後の screenshots で確認する）。
                .font(.system(size: 11.5, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
                .foregroundStyle(text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(fill, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

/// +1 ボタンの押下フィードバック。押している間だけ僅かに縮小・減光し、
/// 「押せた」ことを視覚でも返す（振動に気づきにくい状況の補助。
/// レビュー 小-2。プロトタイプの :active 変化に相当）。
private struct PlusOneButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}
