import SwiftUI

/// W4 釣行終了の確認。
///
/// 合計と魚種別内訳を見せてから確定する。「確定して終了」で初めて
/// 釣行が finished になり、直後のサマリー（W4B）へ進む（振動はさせない）。
struct W4FinishView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 8) {
                    VStack(spacing: 0) {
                        Text("\(session.totalCount)")
                            .font(.system(size: 52, weight: .black))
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
                }
                .padding(.horizontal, 16)
            }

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
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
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
struct W4SummaryView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        let summary = session.finishSummary
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 8) {
                    Text("釣果サマリー")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textSub)
                        .padding(.top, 4)

                    VStack(spacing: 0) {
                        Text("\(summary?.total ?? 0)")
                            .font(.system(size: 52, weight: .black))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        Text("匹（合計）")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSub)
                    }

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
                                .padding(.vertical, 6)
                                Divider()
                                    .overlay(palette.border)
                            }
                        }
                    } else {
                        Text("今回は釣果なし")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textSub)
                    }
                }
                .padding(.horizontal, 16)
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
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}
