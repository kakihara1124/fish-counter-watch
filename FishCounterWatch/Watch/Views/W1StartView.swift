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
///
/// 夜間切替ボタンは「本命魚種」の見出し行の右端に置く。当初は ZStack で
/// 右上に重ねていたが、内容が縦に伸びる条件では魚種ボタンと重なって
/// 押せなくなる実機不具合が出たため（2026-12-12 実機フィードバック
/// 項目16）、レイアウトの中に席を持たせて重なり自体を無くした。
/// その後の実機フィードバック項目20（同日）で「ボタンが下の魚種ボタンに
/// 近すぎる」との指摘があり、見出し行と魚種ボタンの間隔を 6pt → 12pt に
/// 広げた（内容が中央集約される条件では、間隔を広げた分ボタン自体も
/// わずかに上へ寄る）。
///
/// スクロールの目印（項目22、同日）: 「W1 がスクロールできることが
/// 分かりづらかった」という感想を受け、内容が表示領域より高い場合だけ
/// 画面下端に小さなシェブロンを出す（タップは妨げない・装飾のみ）。
/// スクロール位置に連動した出し分けはしていない（既知の割り切り）。
struct W1StartView: View {
    @Bindable var session: WatchSessionModel

    /// スクロール内容の実測高さ（目印の表示判定用）。
    /// PreferenceKey を ScrollView 内の背景で測る方法は、watchOS では
    /// 表示範囲に切り取られた高さが返り溢れを検出できなかったため、
    /// 内容自身のフレームを onGeometryChange で測る。
    @State private var contentHeight: CGFloat = 0

    /// ScrollView 自体の表示領域の高さ。内容の minHeight と溢れ判定は
    /// 画面全体ではなくこの実寸に対して行う（画面全体を基準にすると、
    /// セーフエリア分だけ内容が常に溢れた扱いになり、収まる条件でも
    /// 目印が出てしまうため）。
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        let palette = session.palette
        ScrollView {
        VStack(spacing: 12) {
            // 本命魚種（ボタン1個。タップで全魚種リスト W1B を開く）
            // 見出し行（右端に夜間切替ボタン）から魚種ボタンまでは 12pt 空ける
            // （項目20: 夜間ボタンと下のリストが近すぎるという実機指摘）。
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("本命魚種")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSub)
                    Spacer(minLength: 0)
                    // 夜間モードのその場切替（2026-12-11 実機フィードバック項目1）。
                    // 見出し行の右端に置き、他の要素とは決して重ならない。
                    if session.canUseNightMode {
                        nightToggleButton(palette: palette)
                    }
                }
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
                .accessibilityIdentifier("start-species-button")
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
        .frame(minHeight: viewportHeight, alignment: .center)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { _, newHeight in
            contentHeight = newHeight
        }
        }
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { _, newHeight in
            viewportHeight = newHeight
        }
        // 内容が溢れているときだけ、下端に「下に続きがある」目印を出す
        // （項目22）。タップは妨げない。
        .overlay(alignment: .bottom) {
            if viewportHeight > 0, contentHeight > viewportHeight + 0.5 {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSub)
                    .padding(.bottom, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .sheet(isPresented: $session.showLocationExplanation) {
            LocationExplanationView(session: session)
        }
    }

    /// 夜間モードのその場切替ボタン（本命魚種の見出し行の右端）。
    ///
    /// 赤背景（夜間）⇔通常背景を Watch 側だけで切り替える。アイコンは
    /// 「押すと移る先」ではなく「いまの状態」を出す: 夜間=月／通常=太陽で
    /// 状態表示する。タップのたびに「設定に従う → 逆向きに固定 → 設定の
    /// 向きに固定 → 設定に従う」と循環する（上書きの解除もタップで
    /// たどり着ける）。
    /// 長押しは使わない: onLongPressGesture を置くと、同じ画面の
    /// 本命ボタン等のタップ認識が長押しの失敗待ちになり、短タップで
    /// 反応しなくなる実機不具合が出たため（2026-12-12 実機報告）。
    /// ヒット領域は円全体（36pt 四方）。以前は ZStack で右上に重ねて
    /// いたため、内容が縦に伸びると魚種ボタンに重なり押せなくなった
    /// （同日 実機フィードバック項目16）。レイアウト内に置くことで
    /// 重なりを構造的に無くした。見出し行の下（魚種ボタンまで）の
    /// 間隔は項目20で 12pt に広げてある。
    /// 夜間モードが使えないプランではボタン自体を出さない（レビュー 中）。
    private func nightToggleButton(palette: WatchPalette) -> some View {
        Button {
            session.cycleNightMode()
        } label: {
            Image(systemName: session.isNight ? "moon.fill" : "sun.max.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(session.isNight ? palette.accent : palette.actionBright)
                .frame(width: 36, height: 36)
                .background(palette.surface, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            session.hasNightOverride
                ? (session.isNight ? "夜間モードで固定中。タップで切替" : "通常モードで固定中。タップで切替")
                : (session.isNight ? "夜間モード（設定どおり）。タップで切替" : "通常モード（設定どおり）。タップで切替")
        )
        .accessibilityIdentifier("night-mode-toggle")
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
