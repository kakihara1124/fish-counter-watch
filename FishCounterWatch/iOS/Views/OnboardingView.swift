import SwiftUI
import FishingCore

/// 初回案内（オンボーディング）。3ページのページング式。
///
/// 初回起動時は `ContentView` のゲートから表示し、完了／スキップで
/// `OnboardingStore.markCompleted()` を記録してから呼び出し元の
/// クロージャで閉じる。使い方ガイドからの再表示でもそのまま使える
/// よう、再表示モード（`showsCloseButton`）では「閉じる」ボタンで
/// いつでも戻れるようにする。
///
/// 文言は専門用語を避けた平易な日本語にし、分析原則に従って
/// 断定・予測表現は使わない。配色は「夜の海」（`PhonePalette`）。
struct OnboardingView: View {
    /// 再表示モードかどうか。true のとき上部に「閉じる」を出す。
    var showsCloseButton = false
    /// 終了時に呼ばれるクロージャ（ゲートの解除／シートを閉じる）。
    var onFinish: () -> Void

    private let store = OnboardingStore()
    @State private var page = 0

    private struct Page {
        let systemImage: String
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(
            systemImage: "hand.tap.fill",
            title: "魚が上がった瞬間に数える",
            body: "Apple Watch の大きなボタンをタップして、釣れた数を数えるアプリです。ボタンは大きく、画面をよく見なくても押せます。記録は iPhone に残ります。"
        ),
        Page(
            systemImage: "applewatch",
            title: "釣行は Watch で始める",
            body: "釣行の開始とカウントは Watch で行います。今の数は、Watch の文字盤（コンプリケーション）にも出ます。文字盤への追加は、文字盤を長押しして「編集」を押し、コンプリケーションの場所を選んで「釣果カウンター」を選んでください。"
        ),
        Page(
            systemImage: "star.fill",
            title: "全員プロでスタート",
            body: "最初の1ヶ月は、プロの機能を無料で使えます。課金の登録は不要です。1ヶ月後に、スタンダード（年¥500）かプロ（年¥1,500）を選べます。選ばなければ課金はされず、フリーに移ります。"
        ),
    ]

    private var isLastPage: Bool { page == pages.count - 1 }

    var body: some View {
        ZStack {
            PhonePalette.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                TabView(selection: $page) {
                    ForEach(pages.indices, id: \.self) { index in
                        pageView(pages[index])
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                bottomButton
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 上部バー（閉じる／スキップ）

    private var topBar: some View {
        HStack {
            if showsCloseButton {
                Button("閉じる") { onFinish() }
                    .font(.system(size: 15))
                    .foregroundStyle(PhonePalette.accent)
            }
            Spacer()
            if !showsCloseButton, !isLastPage {
                Button("スキップ") { finish() }
                    .font(.system(size: 15))
                    .foregroundStyle(PhonePalette.textSub)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .frame(minHeight: 32)
    }

    // MARK: - ページ本体

    private func pageView(_ content: Page) -> some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: content.systemImage)
                .font(.system(size: 64))
                .foregroundStyle(PhonePalette.action)

            Text(content.title)
                .font(.system(size: 24, weight: .heavy))
                .foregroundStyle(PhonePalette.text)
                .multilineTextAlignment(.center)

            Text(content.body)
                .font(.system(size: 15))
                .foregroundStyle(PhonePalette.textSub)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    // MARK: - 下部ボタン

    private var bottomButton: some View {
        Button {
            if isLastPage {
                finish()
            } else {
                withAnimation { page += 1 }
            }
        } label: {
            Text(isLastPage ? "はじめる" : "次へ")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(PhonePalette.bg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(PhonePalette.action, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    /// 完了を記録してから閉じる（「はじめる」／「スキップ」共通）。
    private func finish() {
        store.markCompleted()
        onFinish()
    }
}

#Preview {
    OnboardingView(onFinish: {})
}
