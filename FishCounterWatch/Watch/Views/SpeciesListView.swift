import SwiftUI
import FishingCore

/// 魚種リスト。W1B（本命選択）と W3（釣行中の切替）で共用する。
///
/// どちらも「登録済みの全魚種リスト」を頻度順で出す（候補制・その他ボタンは
/// 廃止済み。2026-12-09 決定）。違いは:
/// - W1B: 名前だけ。選ぶと W1 に戻る
/// - W3: 魚種ごとの現在カウントつき。現在の魚種を強調し、選ぶと W2 に戻る
struct SpeciesListView: View {
    enum Mode {
        case startSelection
        case switching
    }

    var session: WatchSessionModel
    let mode: Mode

    var body: some View {
        let palette = session.palette
        VStack(spacing: 4) {
            Text(mode == .startSelection ? "本命魚種を選ぶ" : "魚種を切替")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSub)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            if session.orderedCandidates.isEmpty {
                // 魚種が1件もない場合の案内（レビュー 中-4）。
                // 理由と次のアクションを最小限の文言で出す。
                VStack(spacing: 10) {
                    Spacer()
                    Text("魚種がまだ登録されていません。「新規作成」からその場で追加できます")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSub)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button {
                        session.goToCreateSpecies()
                    } label: {
                        // リスト行と同じく plus アイコン＋「新規作成」の表記に揃える。
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13))
                            Text("新規作成")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(palette.actionText)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    Button {
                        session.backFromSpeciesList()
                    } label: {
                        Text("戻る")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(palette.pillText)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 8)
                            .background(palette.pillFill, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
            List {
                ForEach(session.orderedCandidates) { species in
                    let locked = mode == .switching && session.isSpeciesLocked(species.id)
                    Button {
                        session.chooseSpecies(species.id)
                    } label: {
                        HStack {
                            Text(species.name)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(locked ? palette.textSub : palette.textPrimary)
                            Spacer()
                            if locked {
                                // フリーは本命1種のみ（プラン制限）。行は見せて
                                // ロックを示し、選択は受け付けない。
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textSub)
                            } else if mode == .switching {
                                Text("\(session.countsBySpecies[species.id] ?? 0)匹")
                                    .font(.system(size: 13, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textSub)
                            }
                        }
                        // 行全体をヒット領域にし、縦も広げて短タップを拾いやすくする
                        // （carousel リストは行タップが不安定な既知の癖があるため）
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(locked)
                    .listRowBackground(rowBackground(for: species, palette: palette))
                }

                // その場で魚種を新規作成する行（両モード共通）。
                // 魚種行と同じ地（surface + border）で揃える。
                Button {
                    session.goToCreateSpecies()
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.actionBright)
                        Text("新規作成")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.accent)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(palette.border, lineWidth: 1.5)
                        )
                )

                Button {
                    session.backFromSpeciesList()
                } label: {
                    Text("戻る")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.pillText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(palette.pillFill)
                )
            }
            .listStyle(.carousel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }

    /// 行の地。切替モードで「現在の魚種」の行だけ枠と地を変えて示す。
    private func rowBackground(for species: Species, palette: WatchPalette) -> some View {
        let isCurrent = mode == .switching && species.id == session.currentSpeciesID
        return RoundedRectangle(cornerRadius: 8)
            .fill(isCurrent ? palette.surfaceCurrent : palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isCurrent ? palette.actionBright : palette.border, lineWidth: 1.5)
            )
    }
}
