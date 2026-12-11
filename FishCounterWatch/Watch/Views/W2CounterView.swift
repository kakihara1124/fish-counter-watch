import SwiftUI

/// W2 カウンター（主画面）。
///
/// - 主表示は「現在の魚種」の数（特大・96pt 級）。魚種ごとに 0 から数える
/// - 総数は小さく補助表示する
/// - +1 ボタンは画面のほぼ全面。ボタン自体に背景は持たせず、状態色は
///   画面全体の背景として数字の背後から広げる
///   （通常=深緑／接近=琥珀／到達=赤）。見ないで押せることが最優先
/// - リリースボタンはキープ上限 ON の釣行でのみ出す（決定事項B）
/// - W5（上限アラート）はこの画面の上に重ねる
struct W2CounterView: View {
    var session: WatchSessionModel

    /// +1 のたびに数字を軽く拡大して戻す（プロトタイプの pop。波紋は付けない）。
    @State private var countScale: CGFloat = 1

    var body: some View {
        let palette = session.palette
        ZStack {
            // 状態色は +1 ボタンの矩形背景ではなく、W2 全体の背景として敷く。
            // 外周色は画面背景と一致するため、パネルの境界や角は見えない。
            RadialGradient(
                colors: palette.plusOneGradient(status: session.limitStatus),
                center: UnitPoint(x: 0.5, y: 0.42),
                startRadius: 4,
                endRadius: 260
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // 魚種名＋上限の状態
                HStack(alignment: .firstTextBaseline) {
                    Text(session.name(for: session.currentSpeciesID))
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(palette.accent)
                    Spacer()
                    if let limitLabel {
                        Text(limitLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSub)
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

                // 下段ボタン（戻す／リリース／魚種／終了）
                HStack(spacing: 6) {
                    barButton("戻す", fill: palette.undoFill, text: palette.warn, palette: palette) {
                        session.undo()
                    }
                    if session.hasLimit {
                        barButton("リリース", fill: palette.pillFill, text: palette.pillText, palette: palette) {
                            session.release()
                        }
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
                        .foregroundStyle(Color(fcHex: 0x241A00))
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
                // 4ボタン時（上限あり釣行）は幅が狭く、「リリース」が縦に
                // 折り返す崩れがあった。意味・配置は変えず、1行固定＋
                // 最小縮小＋ボタン数に応じた文字サイズで実寸でも破綻させない。
                // 最小縮小率は4ボタン時のみ 0.6 まで許す（レビュー 中-2
                // 対応: 41mm の静的概算では 0.7 直前まで縮む計算のため、
                // 切り捨て側ではなく縮小側へ安全マージンを取る。3ボタン時は
                // 従来どおり 0.7 で見た目を変えない。実測は CI 復旧後の
                // screenshots で確認する）。
                .font(.system(size: session.hasLimit ? 11.5 : 13, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(session.hasLimit ? 0.6 : 0.7)
                .allowsTightening(true)
                .foregroundStyle(text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(fill, in: Capsule())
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
