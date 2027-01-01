# 生如夏花 · VivaNative

SwiftUI 编写的非官方 iOS 17+ 论坛客户端。支持主题与回复搜索、按楼层定位、附件上传、视频播放与下载、阅读缓存和应用内网络设置。

默认直连 bbs2.viva-la-vita.org。启用备用代理后，连接失败时通过应用内 VLESS 节点访问 bbs.viva-la-vita.org，恢复后自动返回直连。

## 构建

在安装 Xcode 26、XcodeGen 与 Go 1.26 的 Apple Silicon Mac 上执行 bash scripts/build-mac.sh，生成未签名 IPA。安装前需为主应用和 VideoAction.appex 分别配置签名。应用图标取自论坛公开 Logo，来源见图标目录。

## 测试

GitHub Actions 运行 Go 测试与 iOS 模拟器测试，使用模拟数据。请勿向公开仓库、日志或反馈中上传账号密码、订阅地址或包含令牌的链接。
