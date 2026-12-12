import SwiftUI

/// 魚種の新規作成。W1B（本命選択）/ W3（魚種切替）のリストから遷移する。
///
/// 名前の入力は watchOS 標準のテキスト入力に委ねる（タップで音声入力・
/// iPhone キーボード等がシステムから提示される）。作成すると、そのまま
/// 遷移元に応じた選択まで進む（開始前なら本命に設定、釣行中なら現在魚種
/// に切替。フリー釣行中でロックされる場合は一覧へ戻るのみ）。
/// 作成自体は全プランで可能（魚種マスタの編集はフリーでも可）。
struct SpeciesCreateView: View {
    var session: WatchSessionModel
    @State private var name = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let palette = session.palette
        VStack(spacing: 8) {
            Text("魚種を新規作成")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSub)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            TextField("魚種名", text: $name)
                .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Button {
                    session.cancelCreateSpecies()
                } label: {
                    Text("キャンセル")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.pillText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(palette.pillFill, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    session.createSpeciesAndSelect(name: name)
                } label: {
                    Text("作成")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.actionText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(palette.actionFill, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(trimmedName.isEmpty)
            }
            .padding(.horizontal, 16)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}
