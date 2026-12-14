import SwiftUI

/// 使い方ガイド。設定タブから開く解説画面。
///
/// 説明文は通常画面には足さず、このガイドに集約する（ユーザー方針）。
/// 内容はデータ配列（セクション＋項目）で持ち、項目は見出し＋
/// 1〜3文の平易な説明にする。断定・予測表現は使わない。
/// 「初回案内をもう一度見る」だけはボタン付きの特殊項目として扱う。
struct GuideView: View {
    @State private var showsOnboarding = false

    // 型名は SwiftUI の `Section` と衝突しないよう Guide を前置する
    // （`Section` と名付けると View 本体の SwiftUI.Section が
    // シャドーイングされ、ビルドエラーになる）。
    private struct GuideItem {
        let title: String
        let body: String
        /// 初回案内の再表示ボタンを付ける項目かどうか。
        var showsOnboardingButton = false
    }

    private struct GuideSection {
        let title: String
        let items: [GuideItem]
    }

    private let sections: [GuideSection] = [
        GuideSection(title: "はじめに", items: [
            GuideItem(
                title: "このアプリでできること",
                body: "Apple Watch で、魚が上がった瞬間にタップして数を数えるアプリです。釣行の記録は iPhone に残り、あとから履歴や分析で見返せます。"
            ),
            GuideItem(
                title: "初回案内をもう一度見る",
                body: "アプリを初めて開いたときに出る案内を、もう一度見ることができます。",
                showsOnboardingButton: true
            ),
        ]),
        GuideSection(title: "iPhoneの画面", items: [
            GuideItem(
                title: "ホーム",
                body: "いま釣行中かどうかと、進行中の釣行の合計が見られます。Watch と同じ記録がそのまま表示されます。"
            ),
            GuideItem(
                title: "履歴",
                body: "終わった釣行の一覧です。釣行を選ぶと、魚種ごとの数や場所の名前の編集、レポート画像の共有ができます。"
            ),
            GuideItem(
                title: "分析",
                body: "これまでの記録を、魚種や時間帯などの切り口で集計して表示します。潮汐（潮の満ち引き）や月齢と記録を並べて見る分析もあります。集計は記録をもとにした事実の表示で、これからの釣れ方を示すものではありません。"
            ),
            GuideItem(
                title: "設定",
                body: "魚種やフィールドの追加・変更、キープ上限の既定値、夜間モード、プランの確認と変更、データの書き出しができます。"
            ),
        ]),
        GuideSection(title: "Watchの画面", items: [
            GuideItem(
                title: "開始",
                body: "釣行を始めるときの画面です。本命の魚種と、フィールド（釣り場の種類）を選んで開始します。"
            ),
            GuideItem(
                title: "カウント",
                body: "大きなボタンのタップで +1 します。魚種の切り替え、1つ戻す操作、キープせずに放すリリースの記録もこの画面で行います。"
            ),
            GuideItem(
                title: "終了",
                body: "釣行を終えると、合計と魚種ごとの数のサマリーが出ます。内容を確認して終了します。"
            ),
        ]),
        GuideSection(title: "機能", items: [
            GuideItem(
                title: "カウントと魚種の切り替え",
                body: "カウントは、いま選んでいる魚種に入ります。魚種を切り替えると、その魚種の数は0から数え直しになり、合計はそのまま残ります。切り替えは釣行の途中でもできます。"
            ),
            GuideItem(
                title: "フィールド（釣り場の種類）",
                body: "船や堤防など、釣り場の種類です。釣行の開始時に選びます。種類は設定で追加・変更でき、名前の変更は過去の記録にも反映されます。"
            ),
            GuideItem(
                title: "夜間モード",
                body: "暗い場所で見やすい赤系の表示に切り替えます。設定で自動／ON／OFFを選べるほか、Watch でも切り替えられます。スタンダード以上のプランで使えます。"
            ),
            GuideItem(
                title: "キープ上限アラート",
                body: "キープする数の上限を決めておくと、上限に近づくと進捗バーの色が変わり、上限に達したときは画面と振動で知らせます。既定では OFF で、設定で ON にしたときだけ Watch の開始画面に表示されます。スタンダード以上のプランで使えます。"
            ),
            GuideItem(
                title: "場所とGPS",
                body: "場所の名前は自動では付きません。釣行の開始時に GPS の座標の取得を試み、タップごとにその時点の最新の座標を記録に付けます。ただし、位置情報の許可がない場合や、受信状況・精度の条件によっては記録されないこともあります。場所の名前は、あとから履歴の釣行詳細で自分で付けられます。座標は端末の中だけにあり、書き出しには含まれません。"
            ),
            GuideItem(
                title: "コンプリケーション",
                body: "Watch の文字盤に今の数を出すことができます。追加は、文字盤を長押しして「編集」を押し、コンプリケーションの場所を選んで「釣果カウンター」を選んでください。"
            ),
            GuideItem(
                title: "サイズ記録",
                body: "釣れた魚の大きさを記録できます。保存は cm で行い、表示と入力は設定で cm／inch を切り替えられます。プロで使えます。"
            ),
            GuideItem(
                title: "プランと初月無料",
                body: "プランはフリー／スタンダード（年¥500）／プロ（年¥1,500）の3つです。全員プロでスタートし、最初の1ヶ月はプロ機能が無料で、課金の登録は不要です。スタンダードは魚種と履歴が無制限になり、上限アラートと夜間モードが使えます。プロでは分析・サイズ記録・CSV書き出しも使えます。プランの変更は解約不要で、設定のプラン欄からそのまま切り替えられます。変更の反映は、アップグレードはすぐに、ダウングレードは次回更新日からです。"
            ),
            GuideItem(
                title: "フリーの制限",
                body: "フリーでは、履歴は直近30日分まで見られ、釣行で使える魚種は本命の1つだけです。記録のデータ自体は消えず、プランに入るとまた見られます。"
            ),
            GuideItem(
                title: "レポート画像の共有",
                body: "釣行の結果を1枚の画像にして共有できます。履歴で釣行を選び、「レポート画像を共有」を押すと共有画面が開きます。"
            ),
            GuideItem(
                title: "CSV・JSON書き出し",
                body: "記録はファイルに書き出せます。JSONは全プランで、CSVはプロで使えます。設定のデータ欄から書き出し、そのまま共有できます。"
            ),
            GuideItem(
                title: "データは端末内とiCloud",
                body: "データは端末の中と iCloud に保存します。専用のサーバーは使っていません。"
            ),
        ]),
    ]

    var body: some View {
        List {
            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(section.items, id: \.title) { item in
                        itemRow(item)
                    }
                } header: {
                    Text(section.title)
                        .phoneSectionHeader()
                        .foregroundStyle(PhonePalette.textSub)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.bg)
        .navigationTitle("使い方ガイド")
        .fullScreenCover(isPresented: $showsOnboarding) {
            OnboardingView(showsCloseButton: true) {
                showsOnboarding = false
            }
        }
    }

    private func itemRow(_ item: GuideItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PhonePalette.text)
            Text(item.body)
                .font(.system(size: 13))
                .foregroundStyle(PhonePalette.textSub)
                .fixedSize(horizontal: false, vertical: true)
            if item.showsOnboardingButton {
                Button("初回案内を見る") {
                    showsOnboarding = true
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PhonePalette.accent)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
        .phoneListRow()
    }
}

#Preview {
    NavigationStack {
        GuideView()
    }
}
