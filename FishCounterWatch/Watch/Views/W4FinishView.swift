import SwiftUI

/// W4 釣行終了の確認。
///
/// 合計と魚種別内訳を見せてから確定する。「確定して終了」で初めて
/// 釣行が finished になり、直後のサマリー（W4B）へ進む（振動はさせない）。
///
/// レイアウトは W1 と同じ「画面全体が1つの ScrollView」方式にする。
/// 以前は合計ヘッダー＋内訳（ScrollView）とボタン列を VStack で
/// 挟んでいたが、watchOS では挟まれた ScrollView の高さが潰れ、
/// 「匹（合計）」が「確定して終了」ボタンの裏に隠れたり、内訳の行が
/// 表示範囲に入らなかったりする実機不具合が出た（2026-12-12 実機
/// フィードバック項目21）。ヘッダー・内訳・ボタンをすべて同じ
/// スクロールの中に入れ、内容が収まるときは中央に集約し、溢れる
/// ときはスクロールで全要素に届く形に統一した。
struct W4FinishView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 8) {
                    VStack(spacing: 0) {
                        Text("\(session.totalCount)")
                            .font(.system(size: 44, weight: .black))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        Text("匹（合計）")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSub)
                    }
                    .padding(.top, 4)

                    VStack(spacing: 0) {
                        ForEach(session.breakdown, id: \.speciesID) { row in
                            HStack {
                                Text(row.name)
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text("\(row.count)匹")
                                    .font(.system(size: 14, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textPrimary)
                            }
                            .padding(.vertical, 6)
                            Divider()
                                .overlay(palette.border)
                        }
                    }
                    .padding(.horizontal, 16)

                    VStack(spacing: 7) {
                        Button {
                            session.confirmFinish()
                        } label: {
                            Text("確定して終了")
                                .font(.system(size: 16, weight: .black))
                                .foregroundStyle(palette.actionText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        Button {
                            session.backToCounter()
                        } label: {
                            Text("釣行をつづける")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(palette.pillText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.pillFill, in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
                .frame(maxWidth: .infinity)
                // 収まるときは中央集約、溢れるときはスクロール（W1 と同じ）。
                .frame(minHeight: proxy.size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}

/// W4B 終了直後のサマリー。
///
/// 確定した瞬間の合計と魚種別内訳（匹数順・単位付き）を主役にして見せ、
/// 「完了」で W1 に戻る。実機フィードバック項目17（2026-12-12）:
/// 終了時に「アジ 何匹、サワラ 何匹」がすぐ目に入るようにするための画面。
/// 表示内容は確定時点の控え（`finishSummary`）を使うため、確定後に
/// 釣行データがクリアされても崩れない。
/// 小さい Watch では合計＋内訳が最初の表示範囲に収まりにくいため、
/// 見出しは置かず、合計の数字も W4 と揃えて 44pt に抑え、内訳が
/// できるだけスクロールなしで目に入る寸法にしている（魚種が多い
/// 釣行では従来どおりスクロールで全行見られる）。
/// レイアウトは W4 と同じく画面全体を1つの ScrollView にする
/// （項目21: 挟まれた ScrollView が潰れて内訳が見えない不具合対策）。
struct W4SummaryView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        let summary = session.finishSummary
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    VStack(spacing: 0) {
                        Text("\(summary?.total ?? 0)")
                            .font(.system(size: 44, weight: .black))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        Text("匹（合計）")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSub)
                    }
                    .padding(.top, 4)

                    if let rows = summary?.rows, !rows.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(rows, id: \.speciesID) { row in
                                HStack {
                                    Text(row.name)
                                        .font(.system(size: 14))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    Text("\(row.count)匹")
                                        .font(.system(size: 14, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.textPrimary)
                                }
                                .padding(.vertical, 5)
                                Divider()
                                    .overlay(palette.border)
                            }
                        }
                        .padding(.horizontal, 16)
                    } else {
                        Text("今回は釣果なし")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textSub)
                    }

                    Button {
                        session.closeFinishSummary()
                    } label: {
                        Text("完了")
                            .font(.system(size: 16, weight: .black))
                            .foregroundStyle(palette.actionText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
                .frame(maxWidth: .infinity)
                // 収まるときは中央集約、溢れるときはスクロール（W1 と同じ）。
                .frame(minHeight: proxy.size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}
