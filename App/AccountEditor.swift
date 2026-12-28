import SwiftUI
import PhotosUI

struct RegistrationView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var nickname = ""
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var error: String?
    @State private var completed = false
    private var needsVerification: Bool { store.forum?.flag("flectar-turnstile.signup") == true || store.forum?.flag("fof-recaptcha.signup") == true }
    private var valid: Bool { (3...30).contains(username.count) && email.contains("@") && password.count >= 8 && confirmation == password && (!requiresNickname || !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
    private var requiresNickname: Bool { store.forum?.flag("setNicknameOnRegistration") == true }
    var body: some View {
        Form {
            Section { Text("加入生如夏花").font(.title2.bold()); Text("欢迎加入我们").foregroundStyle(Theme.secondaryText) }
            if completed {
                Section { Label("账号已创建", systemImage: "checkmark.circle"); Text("请检查邮箱完成验证，然后使用新账号登录。"); Button("返回登录") { dismiss() } }
            } else if store.forum == nil {
                Section { ProgressView("正在读取注册要求…"); if let error = store.lastError { InlineError(message: error) { Task { await store.refreshForum() } } } }
            } else if store.forum?.flag("allowSignUp") != true {
                Section { Text("论坛暂未开放注册。") }
            } else if needsVerification {
                Section {
                    Label("完成论坛安全验证", systemImage: "checkmark.shield")
                    Text("论坛注册需要验证码，请在系统浏览器完成注册，然后返回 App 登录。")
                    Link("前往论坛注册", destination: URL(string: "https://bbs.viva-la-vita.org/")!)
                }
            } else {
                Section("账号资料") {
                    TextField("用户名（3–30 位）", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                    if requiresNickname { TextField("昵称", text: $nickname) }
                    TextField("邮箱", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.emailAddress)
                    SecureField("密码（至少 8 位）", text: $password).textContentType(.newPassword)
                    SecureField("再次输入密码", text: $confirmation).textContentType(.newPassword)
                    if !confirmation.isEmpty && confirmation != password { Text("两次输入的密码不一致").font(.footnote).foregroundStyle(Theme.errorText) }
                }.disabled(busy)
                if let error { Section { Text(error).foregroundStyle(Theme.errorText) } }
                Section { Button { Task { await register() } } label: { HStack { if busy { ProgressView() }; Text(busy ? "正在创建…" : "创建账号") } }.disabled(!valid || busy) }
            }
            if let note = store.forum?.text("fof-terms.signup-legal-text"), !note.isEmpty { Section { Text(note).font(.footnote).foregroundStyle(Theme.secondaryText) } }
            Section { Link("用户协议", destination: URL(string: "https://viva-la-vita.org/introduction/terms")!) }
        }.communityPage().navigationTitle("创建论坛账号").navigationBarTitleDisplayMode(.inline)
            .task { await store.refreshForum() }
    }
    private func register() async {
        guard valid && !busy && !needsVerification && store.forum?.flag("allowSignUp") == true else { return }
        busy = true; error = nil; defer { busy = false }
        do {
            _ = try await store.api.register(username: username.trimmingCharacters(in: .whitespacesAndNewlines), email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password, nickname: nickname)
            password = ""; confirmation = ""; completed = true
        } catch { self.error = error.localizedDescription }
    }
}

struct AccountEditorView: View {
    @EnvironmentObject private var store: AppStore
    @State private var username = ""
    @State private var nickname = ""
    @State private var bio = ""
    @State private var email = ""
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmation = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var busy = false
    @State private var message: String?
    @State private var removingAvatar = false
    @State private var owner = ""
    private var user: Resource? { store.user }
    var body: some View {
        Form {
            if let user {
                Section {
                    HStack { Spacer(); AvatarView(user: user, size: 78); Spacer() }.padding(.vertical, 12)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) { Label("更换头像", systemImage: "photo") }
                    if !user.text("avatarUrl").isEmpty { Button("移除头像", role: .destructive) { removingAvatar = true } }
                }
                Section("公开资料") {
                    accountField("用户名") { TextField("用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    accountField("昵称") { TextField("昵称", text: $nickname) }
                    accountField("简介") { TextField("简介", text: $bio, axis: .vertical).lineLimit(3...6) }
                    Text("简介最多 \(store.forum?.attributes["fof-user-bio.maxLength"]?.int ?? 200) 字，用户名能否修改由论坛权限决定。").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Section("账号安全") {
                    accountField("邮箱") { TextField("邮箱", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    accountField("当前密码") { SecureField("请输入当前密码", text: $currentPassword).textContentType(.password) }
                    accountField("新密码") { SecureField("不修改请留空", text: $newPassword).textContentType(.newPassword) }
                    accountField("确认新密码") { SecureField("再次输入新密码", text: $confirmation).textContentType(.newPassword) }
                    Text("修改邮箱或密码需要当前密码。新邮箱可能需要重新验证。").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Section { Button { Task { await save() } } label: { HStack { if busy { ProgressView() }; Text(busy ? "正在保存…" : "保存资料") } }.accessibilityIdentifier("save-account") }
            } else { ContentUnavailableView("请先登录", systemImage: "person.crop.circle") }
        }.disabled(busy).communityPage().navigationTitle("账号资料").navigationBarTitleDisplayMode(.inline)
            .task { owner = store.owner; populate() }
            .onChange(of: selectedPhoto) { _, item in if let item { Task { await upload(item) } } }
            .confirmationDialog("移除当前头像？", isPresented: $removingAvatar) { Button("移除头像", role: .destructive) { Task { await removeAvatar() } } }
            .alert("账号资料", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("好") { message = nil } } message: { Text(message ?? "") }
    }
    private func accountField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            content().accessibilityLabel(title)
        }.padding(.vertical, 5)
    }
    private func populate() {
        username = user?.text("username") ?? ""; nickname = user?.text("nickname") ?? user?.displayName ?? ""
        bio = user?.text("bio") ?? ""; email = user?.text("email") ?? ""
    }
    private func save() async {
        guard let token = store.token, let user, store.owner == owner, !busy else { return }
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { message = "用户名不能为空。"; return }
        guard bio.count <= (store.forum?.attributes["fof-user-bio.maxLength"]?.int ?? 200) else { message = "简介超过论坛允许的长度。"; return }
        guard newPassword.isEmpty || (newPassword.count >= 8 && newPassword == confirmation) else { message = "新密码至少 8 位，并请确认两次输入一致。"; return }
        guard (email == user.text("email") && newPassword.isEmpty) || !currentPassword.isEmpty else { message = "请输入当前密码。"; return }
        var attributes: [String: Any] = [:]
        for (key, value) in [("username", username), ("nickname", nickname), ("bio", bio), ("email", email)] where value != user.text(key) { attributes[key] = value }
        if !newPassword.isEmpty { attributes["password"] = newPassword }
        guard !attributes.isEmpty else { message = "资料没有变化。"; return }
        busy = true; defer { busy = false }
        do {
            let updated = try await store.api.updateAccount(id: user.id, attributes: attributes, currentPassword: currentPassword, token: token)
            guard store.owner == owner else { return }
            store.user = updated; currentPassword = ""; newPassword = ""; confirmation = ""; populate(); message = "资料已保存。"
        } catch { message = error.localizedDescription }
    }
    private func upload(_ item: PhotosPickerItem) async {
        guard let token = store.token, let user, store.owner == owner, !busy else { return }
        busy = true; defer { busy = false; selectedPhoto = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { throw ForumError.message("无法读取这张图片。") }
            let side: CGFloat = 768
            let ratio = min(1, side / max(image.size.width, image.size.height))
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { throw ForumError.message("无法转换图片。") }
            try await store.api.uploadAvatar(jpeg, userID: user.id, token: token)
            if store.owner == owner { await store.refreshForum(); message = "头像已更新。" }
        } catch { message = error.localizedDescription }
    }
    private func removeAvatar() async {
        guard let token = store.token, let user, store.owner == owner, !busy else { return }
        busy = true; defer { busy = false }
        do { _ = try await store.api.send(path: "users/\(user.id)/avatar", method: "DELETE", token: token); if store.owner == owner { await store.refreshForum() } }
        catch { message = error.localizedDescription }
    }
}
