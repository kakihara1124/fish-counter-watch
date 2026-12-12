import SwiftUI

/// W1 釣行開始。
///
/// 初期状態の要素は「本命魚種ボタン／フィールドボタン／開始ボタン」を
/// 画面中央に縦に集約する。フィールドボタンは候補が1件以上ある場合だけ
/// 加える（0件ならフィールドなしで開始できる）。キープ上限の行は、iPhone 設定で ON にした場合だけ加える
/// （2026-12-10 の変更。前回サマリーや潮まわり等の埋め草カードは入れない）。
///
/// レイアウト: 内容が画面に収まるときは中央集約、収まらないとき（小さい
/// Watch でフィールドボタン＋上限行が揃う最悪条件）はスクロールで全要素に
/// 届くよう、ScrollView 内の VStack に表示領域分の minHeight を効かせる。
struct W1StartView: View {
    @Bindable var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        ZStack(alignment: .topTrailing) {
        GeometryReader { proxy in
        ScrollView {
        VStack(spacing: 12) {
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
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(palette.actionBright, lineWidth: 1.5)
                    )
                    // 面全体をヒット領域として明示する（短タップの取りこぼし防止）
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            // フィールド（ボタン1個。タップでフィールドリスト W1C を開く。
            // 本命魚種ボタンと同じ見た目・導線。候補が0件のときは出さない）
            if !session.fieldCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("フィールド")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSub)
                    Button {
                        session.goToStartField()
                    } label: {
                        HStack {
                            Text(session.fieldName(for: session.selectedFieldID))
                                .font(.system(size: 19, weight: .heavy))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(palette.accent)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(palette.actionBright, lineWidth: 1.5)
                        )
                        // 面全体をヒット領域として明示する（短タップの取りこぼし防止）
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }

            // 魚種がまだ届いていないときの案内（レビュー 中-4）。
            // 理由と次のアクションを最小限の文言で出す。
            if session.candidates.isEmpty {
                Text("iPhoneの設定から魚種を追加してください")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSub)
                    .multilineTextAlignment(.center)
            }

            if session.limitRowPresentation != .hidden {
                // キープ上限（iPhone 設定 ON の場合だけ表示。その釣行だけ OFF に
                // しても行は残り、ステッパーに触ると自動 ON。フリーではロック表示）
                HStack(spacing: 3) {
                    if session.isLimitLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(palette.textSub)
                    }
                    // Watch の幅では「キープ上限」が省略されるため、表示は「上限」。
                    // 読み上げ・UI テスト用には正式名を保持する。
                    Text("上限")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textSub)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("キープ上限")
                        .accessibilityIdentifier("keep-limit-label")
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        stepperButton("−", palette: palette) { session.stepLimit(-1) }
                        Text("\(session.limitValue)匹")
                            .font(.system(size: 13, weight: .heavy))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                            .frame(minWidth: 36)
                        stepperButton("＋", palette: palette) { session.stepLimit(1) }
                    }
                    .disabled(session.isLimitLocked)
                    Toggle("", isOn: $session.limitEnabled)
                        .labelsHidden()
                        .tint(palette.actionBright)
                        .scaleEffect(0.82)
                        .frame(width: 42, height: 26)
                        .disabled(session.isLimitLocked)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
            }

            // 開始
            Button {
                session.startTrip()
            } label: {
                Text("釣行スタート")
                    .font(.system(size: 18, weight: .black))
                    .foregroundStyle(palette.actionText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(session.selectedSpeciesID == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        // 収まるときは表示領域いっぱいに広げて中央集約し、
        // 溢れるときは内容の高さで伸びてスクロール対象になる。
        .frame(minHeight: proxy.size.height, alignment: .center)
        }
        }

        // 夜間モードのその場切替（2026-12-11 実機フィードバック項目1）。
        // 右上に置き、赤背景（夜間）⇔通常背景を Watch 側だけで切り替える。
        // アイコンは「押すと移る先」ではなく「いまの状態」を出す:
        // 夜間=月（赤）／通常=太陽（緑）で状態表示する。タップのたびに
        // 「設定に従う → 逆向きに固定 → 設定の向きに固定 → 設定に従う」と
        // 循環する（上書きの解除もタップでたどり着ける）。
        // 長押しは使わない: onLongPressGesture を置くと、同じ画面の
        // 本命ボタン等のタップ認識が長押しの失敗待ちになり、短タップで
        // 反応しなくなる実機不具合が出たため（2026-12-12 実機報告）。
        // 夜間モードが使えないプランではボタン自体を出さない（レビュー 中）。
        if session.canUseNightMode {
            Button {
                session.cycleNightMode()
            } label: {
                Image(systemName: session.isNight ? "moon.fill" : "sun.max.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(session.isNight ? palette.accent : palette.actionBright)
                    .frame(width: 30, height: 30)
                    .background(palette.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .padding(.trailing, 10)
            .accessibilityLabel(
                session.hasNightOverride
                    ? (session.isNight ? "夜間モードで固定中。タップで切替" : "通常モードで固定中。タップで切替")
                    : (session.isNight ? "夜間モード（設定どおり）。タップで切替" : "通常モード（設定どおり）。タップで切替")
            )
            .accessibilityIdentifier("night-mode-toggle")
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .sheet(isPresented: $session.showLocationExplanation) {
            LocationExplanationView(session: session)
        }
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
                .frame(width: 20, height: 20)
                .background(palette.stepperFill, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// 位置情報の説明シート（初回の釣行開始時のみ、OS の許可ダイアログの前に出す）。
///
/// 文脈付きで「何のために・どこに保存され・許可しなくても使える」を伝え、
/// 選択に応じて開始へ進む（プライバシーポリシー草案の文言に合わせる）。
struct LocationExplanationView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("開始時の場所を記録します")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(palette.textPrimary)
                Text("釣行の記録に場所を残すため、開始時に現在地を1回だけ記録します。座標はこの端末の中だけに保存され、外に送られることはありません。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSub)
                Text("許可しなくても釣行は始められます。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSub)

                Button {
                    session.confirmLocationExplanation()
                } label: {
                    Text("許可して開始")
                        .font(.system(size: 15, weight: .black))
                        .foregroundStyle(palette.actionText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    session.startWithoutLocation()
                } label: {
                    Text("許可しないで開始")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.pillText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(palette.pillFill, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}
