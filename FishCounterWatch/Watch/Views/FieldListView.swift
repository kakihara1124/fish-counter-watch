import SwiftUI
import FishingCore

/// フィールドリスト（W1C）。W1 のフィールド選択専用。
///
/// 作りは `SpeciesListView` の startSelection と同じ:
/// - 登録済みの全フィールドを sortOrder 順（リポジトリの返却順）で出す
/// - 名前だけを表示し、現在選択中のフィールドを強調する
/// - 選ぶと W1 に戻る。「戻る」行でも W1 に戻る
struct FieldListView: View {
    var session: WatchSessionModel

    var body: some View {
        let palette = session.palette
        VStack(spacing: 4) {
            Text("フィールドを選ぶ")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSub)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            if session.fieldCandidates.isEmpty {
                // 候補が0件の場合は W1 のボタン自体を出さないため通常は
                // ここに来ないが、同期で全件削除された場合の保険として
                // SpeciesListView と同じ案内＋戻る導線を置く。
                VStack(spacing: 10) {
                    Spacer()
                    Text("フィールドがまだ登録されていません。iPhone側でフィールドが登録されると表示されます")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSub)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button {
                        session.backFromFieldList()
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
                ForEach(session.fieldCandidates) { field in
                    Button {
                        session.chooseField(field.id)
                    } label: {
                        HStack {
                            Text(field.name)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                        }
                        // 行全体をヒット領域にし、縦も広げて短タップを拾いやすくする
                        // （carousel リストは行タップが不安定な既知の癖があるため）
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(rowBackground(for: field, palette: palette))
                }

                Button {
                    session.backFromFieldList()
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

    /// 行の地。現在選択中のフィールドの行だけ枠と地を変えて示す
    /// （SpeciesListView の切替モードの現在魚種の強調と同じ）。
    private func rowBackground(for field: Field, palette: WatchPalette) -> some View {
        let isCurrent = field.id == session.selectedFieldID
        return RoundedRectangle(cornerRadius: 8)
            .fill(isCurrent ? palette.surfaceCurrent : palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isCurrent ? palette.actionBright : palette.border, lineWidth: 1.5)
            )
    }
}
