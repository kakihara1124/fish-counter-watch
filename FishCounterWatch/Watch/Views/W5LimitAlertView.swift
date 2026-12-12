import SwiftUI

/// W5 上限アラート。W2 の上に重なって表示する（独立画面ではない）。
///
/// 出るのは「キープ数が上限に新たに到達した瞬間」だけ。閉じた後は、
/// リリースで上限を下回ってから再到達するまで再表示しない。
struct W5LimitAlertView: View {
    var session: WatchSessionModel

    var body: some View {
        ZStack {
            Color(fcHex: 0x140402, opacity: 0.93)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                Text("上限に\n到達しました")
                    .font(.system(size: 25, weight: .black))
                    .foregroundStyle(Color(fcHex: 0xFF7A6E))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                Text("キープ上限 \(session.trip?.keepLimit ?? 0)匹 に達しました。\nこれ以降はリリースが基本です。")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(fcHex: 0xF0D9D5))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                Button {
                    session.dismissLimitAlert()
                } label: {
                    Text("カウントをつづける")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Color(fcHex: 0x241300))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color(fcHex: 0xE8B34B), in: Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    session.finishFromLimitAlert()
                } label: {
                    Text("釣行を終了する")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Color(fcHex: 0xEDF1F3))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color(fcHex: 0x252F37), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(18)
        }
    }
}
