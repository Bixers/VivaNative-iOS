import UIKit
import UniformTypeIdentifiers

final class ActionViewController: UIViewController {
    private let stack = UIStackView()
    private let info = UILabel()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        let header = UILabel()
        header.text = "复制视频到生如夏花"
        header.font = .preferredFont(forTextStyle: .title2)
        header.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(header)
        info.numberOfLines = 0
        info.textColor = .secondaryLabel
        info.text = "正在读取当前页面…"
        stack.addArrangedSubview(info)
        let done = UIButton(configuration: .plain(), primaryAction: UIAction(title: "关闭") { [weak self] _ in self?.finish() })
        stack.addArrangedSubview(done)
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let type = UTType.propertyList.identifier
        guard let provider = items.flatMap({ $0.attachments ?? [] }).first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else {
            show([], origin: ""); return
        }
        provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] value, _ in
            let result = (value as? NSDictionary)?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String:Any]
            let origin = result?["origin"] as? String ?? ""
            let clips = result?["clips"] as? [String] ?? []
            DispatchQueue.main.async { self?.show(clips, origin: origin) }
        }
    }

    private func show(_ clips: [String], origin: String) {
        info.text = "没有找到可分享的视频。请打开具体视频的详情页，开始播放后再试。受保护的播放器可能不提供可用地址。"
        guard let page = URL(string: origin), page.scheme == "https", let host = page.host else { return }
        for raw in clips.prefix(30) {
            guard let url = URL(string: raw), url.scheme == "https", url.user == nil, let mediaHost = url.host else { continue }
            info.text = "选择视频后，打开生如夏花 → 我的 → 设置 → 视频与下载，粘贴并打开。链接只在本机剪贴板保留 5 分钟。"
            var style = UIButton.Configuration.tinted()
            style.title = "视频 \(stack.arrangedSubviews.count - 2) · \(url.pathExtension.isEmpty ? "媒体" : url.pathExtension.uppercased())"
            style.subtitle = mediaHost
            style.image = UIImage(systemName: "doc.on.doc")
            style.imagePadding = 12
            style.buttonSize = .large
            let button = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in
                guard let data = try? JSONEncoder().encode(["origin":"https://\(host)", "vivaVideo":raw]) else { return }
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:String(decoding: data, as: UTF8.self)]],
                    options: [.localOnly:true, .expirationDate:Date().addingTimeInterval(300)])
                self?.finish()
            })
            stack.insertArrangedSubview(button, at: stack.arrangedSubviews.count - 1)
        }
    }
    private func finish() { extensionContext?.completeRequest(returningItems: nil, completionHandler: nil) }
}
