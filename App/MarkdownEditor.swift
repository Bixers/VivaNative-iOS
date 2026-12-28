import SwiftUI

enum MarkdownEdit {
    static func insert(_ insertion: String, into text: String, selection: NSRange) -> (String, NSRange) {
        let source = text as NSString
        let start = min(max(0, selection.location), source.length)
        let count = min(max(0, selection.length), source.length - start)
        let result = source.replacingCharacters(in: NSRange(location: start, length: count), with: insertion)
        return (result, NSRange(location: start + (insertion as NSString).length, length: 0))
    }
    static func wrap(_ text: String, selection: NSRange, before: String, after: String, placeholder: String) -> (String, NSRange) {
        let source = text as NSString
        let start = min(max(0, selection.location), source.length)
        let count = min(max(0, selection.length), source.length - start)
        let selected = count > 0 ? source.substring(with: NSRange(location: start, length: count)) : placeholder
        let result = insert(before + selected + after, into: text, selection: selection)
        return (result.0, NSRange(location: start + (before as NSString).length, length: (selected as NSString).length))
    }
}

struct NativeMarkdownEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .preferredFont(forTextStyle: .body); view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear; view.textColor = .label; view.delegate = context.coordinator
        view.accessibilityLabel = "正文"; view.accessibilityIdentifier = "composerContent"
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 10, right: 0)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updating = true
        if view.text != text { view.text = text }
        let length = (text as NSString).length
        let range = NSRange(location: min(selection.location, length), length: min(selection.length, max(0, length - selection.location)))
        if view.selectedRange != range { view.selectedRange = range }
        context.coordinator.updating = false
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativeMarkdownEditor
        var updating = false
        init(_ parent: NativeMarkdownEditor) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) { if !updating { parent.text = textView.text; parent.selection = textView.selectedRange } }
        func textViewDidChangeSelection(_ textView: UITextView) { if !updating && parent.selection != textView.selectedRange { parent.selection = textView.selectedRange } }
    }
}

struct MarkdownToolbar: View {
    @Binding var text: String
    @Binding var selection: NSRange
    @State private var mentioning = false
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                action("标题", "textformat.size", "\n## ", "", "标题")
                action("粗体", "bold", "**", "**", "粗体文本")
                action("斜体", "italic", "*", "*", "斜体文本")
                action("删除线", "strikethrough", "~~", "~~", "删除文本")
                action("引用", "quote.opening", "\n> ", "\n", "引用内容")
                action("剧透", "eye.slash", "[spoiler]", "[/spoiler]", "剧透内容")
                action("代码", "chevron.left.forwardslash.chevron.right", "\n```\n", "\n```\n", "代码块")
                action("链接", "link", "[", "](https://)", "链接文字")
                action("无序列表", "list.bullet", "\n- ", "\n", "列表项目")
                action("有序列表", "list.number", "\n1. ", "\n", "列表项目")
                Button { mentioning = true } label: { Image(systemName: "at").frame(width: 44, height: 44) }.accessibilityLabel("提及成员")
            }.foregroundStyle(Theme.tint)
        }.buttonStyle(.plain)
            .sheet(isPresented: $mentioning) { MentionPicker { member in
                let result = MarkdownEdit.insert("@\"\(member.displayName)\"#\(member.id) ", into: text, selection: selection)
                text = result.0; selection = result.1
            } }
    }
    private func action(_ title: String, _ icon: String, _ before: String, _ after: String, _ placeholder: String) -> some View {
        Button {
            let result = MarkdownEdit.wrap(text, selection: selection, before: before, after: after, placeholder: placeholder)
            text = result.0; selection = result.1
        } label: { Image(systemName: icon).frame(width: 44, height: 44) }.accessibilityLabel(title)
    }
}

struct MentionPicker: View {
    let select: (Resource) -> Void
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var members: [Resource] = []
    @State private var error: String?
    @State private var loading = false
    var body: some View {
        NavigationStack {
            List {
                TextField("输入用户名", text: $query).textInputAutocapitalization(.never)
                if loading { ProgressView() }
                if let error { Text(error).foregroundStyle(Theme.errorText) }
                ForEach(members) { user in Button { select(user); dismiss() } label: { HStack { AvatarView(user: user); Text(user.displayName); Text("@" + user.text("username")).foregroundStyle(Theme.secondaryText) }.frame(minHeight: 44) } }
                if !loading && members.isEmpty && !query.isEmpty && error == nil { Text("没有找到成员") }
            }.communityPage().navigationTitle("提及成员").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
                .task(id: query) {
                    members = []; error = nil
                    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { loading = false; return }
                    loading = true
                    do {
                        try await Task.sleep(for: .milliseconds(350))
                        let result = try await store.api.searchMembers(query, token: store.token)
                        try Task.checkCancellation(); members = result; loading = false
                    } catch is CancellationError {} catch { if !Task.isCancelled { self.error = error.localizedDescription; loading = false } }
                }
        }
    }
}
