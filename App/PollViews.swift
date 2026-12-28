import SwiftUI

struct PollDraftFields: View {
    @Binding var draft: PollDraft
    let maxOptions: Int
    var body: some View {
        TextField("投票问题", text: $draft.question).accessibilityIdentifier("poll-question")
        ForEach(draft.answers.indices, id: \.self) { i in
            TextField("选项 \(i + 1)", text: $draft.answers[i]).accessibilityIdentifier("poll-option-\(i)")
        }
        if draft.answers.count < maxOptions { Button("添加选项") { draft.answers.append("") } }
        if draft.answers.count > 2 { Button("移除最后一个选项", role: .destructive) { draft.answers.removeLast() } }
        Toggle("允许多选", isOn: $draft.multiple)
        if draft.multiple { Stepper("最多选择 \(draft.maxVotes) 项", value: $draft.maxVotes, in: 2...max(2, draft.answers.count)) }
        Toggle("允许修改投票", isOn: $draft.allowChange)
        Toggle("公开投票参与者", isOn: $draft.publicVotes)
    }
}

struct PollCard: View {
    let poll: ForumPoll
    var refresh: () async -> Void
    @EnvironmentObject private var store: AppStore
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(poll.resource.text("question"), systemImage: "chart.bar.xaxis").font(.headline)
            Text(poll.resource.flag("hasEnded") ? "投票已结束" : (poll.resource.flag("allowMultipleVotes") ? "多选 · 最多 \(poll.resource.count("maxVotes") > 0 ? poll.resource.count("maxVotes") : poll.options.count) 项" : "单选"))
                .font(.caption).foregroundStyle(Theme.secondaryText)
            ForEach(poll.options) { option in
                Button {
                    if poll.resource.flag("allowMultipleVotes") {
                        if selected.contains(option.id) { selected.remove(option.id) } else { selected.insert(option.id) }
                    } else { selected = [option.id] }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected.contains(option.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.tint)
                        Text(option.text("answer")).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Spacer()
                        if let votes = option.attributes["voteCount"]?.int { Text("\(votes) 票").font(.caption).foregroundStyle(Theme.secondaryText) }
                    }.padding(12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(selected.contains(option.id) ? Theme.brandSoft : Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).disabled(busy || !poll.canVote).accessibilityAddTraits(selected.contains(option.id) ? [.isSelected] : [])
            }
            if let count = poll.resource.attributes["voteCount"]?.int { Text("共 \(count) 票").font(.caption).foregroundStyle(Theme.secondaryText) }
            if store.session == nil { Button("登录后投票") { store.showLogin = true } }
            else if poll.canVote { Button { Task { await vote() } } label: { HStack { if busy { ProgressView() }; Text(poll.selected.isEmpty ? "投票" : "保存投票") } }.buttonStyle(.borderedProminent).disabled(busy || selected.isEmpty || selected == poll.selected) }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.errorText) }
        }.padding(.vertical, 10).task(id: poll.selected) { selected = poll.selected }
    }
    private func vote() async {
        guard let token = store.token, !busy else { return }
        busy = true; error = nil; defer { busy = false }
        do { _ = try await store.api.vote(poll: poll, choices: selected, token: token); await refresh() }
        catch { self.error = error.localizedDescription }
    }
}
