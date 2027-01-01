import XCTest
import Network
@testable import VivaNative

final class NetworkTests: XCTestCase {
    let id = "123e4567-e89b-42d3-a456-426614174000"
    func testSubscriptionSelectsMetaFormatForMixedProvider() async throws {
        let link = "https://feed.example/subscription?key=synthetic"
        let result = try await SubscriptionImport.load(link) { request in
            XCTAssertEqual(request.url?.absoluteString, link)
            guard request.value(forHTTPHeaderField: "User-Agent") == "Clash.Meta/1.19.0" else {
                return "proxies: [{type: ss, name: Legacy}]"
            }
            return """
            proxies:
              - {type: hysteria2, name: Other}
              - {type: vless, name: Vision, server: edge.example, port: 443, uuid: 123e4567-e89b-42d3-a456-426614174000, tls: true, flow: xtls-rprx-vision, servername: www.example.org, reality-opts: {public-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA, short-id: "aa12"}}
              - {type: vless, name: WebSocket, server: ws.example, port: 443, uuid: 123e4567-e89b-42d3-a456-426614174000, network: ws, tls: true, ws-opts: {path: /ws}}
            """
        }
        XCTAssertEqual(result.nodes.map(\.name), ["Vision", "WebSocket"])
        XCTAssertEqual(result.source, link)
        XCTAssertTrue(result.enabled)
    }
    @MainActor
    func testBackgroundClosesRetainedTunnelsAndRestoresOnlyEnabledProfile() async throws {
        let old = ForumNetwork.shared.current
        defer { VivaSetActive(1); ForumNetwork.shared.install(old) }
        let manager = NodeManager(testScores: [0: 50])
        await manager.importNodes("vless://\(id)@127.0.0.1:9999?security=none#Local")
        XCTAssertNil(ForumNetwork.shared.current.tunnel)
        _ = try? manager.fallback(after: ForumNetwork.shared.current)
        let first = ForumNetwork.shared.current
        manager.select(0)
        let second = ForumNetwork.shared.current
        let asset = URL(string: "https://media.example/test.mp4")!
        XCTAssertNotNil(first.playbackURL(asset))
        XCTAssertNotNil(second.playbackURL(asset))
        manager.disconnectForBackground()
        XCTAssertTrue(ForumNetwork.shared.current.blocked)
        XCTAssertNil(first.playbackURL(asset))
        XCTAssertNil(second.playbackURL(asset))
        XCTAssertTrue(manager.profile.enabled)
        XCTAssertThrowsError(try ForumTunnel(node: XCTUnwrap(manager.profile.active)))
        manager.reconnectForForeground()
        XCTAssertNil(ForumNetwork.shared.current.tunnel)
        XCTAssertEqual(ForumNetwork.shared.current.site, .mirror)
        _ = try manager.fallback(after: ForumNetwork.shared.current)
        XCTAssertNotNil(ForumNetwork.shared.current.tunnel)
        XCTAssertNotNil(ForumNetwork.shared.current.playbackURL(asset))
        XCTAssertNil(first.playbackURL(asset))
        XCTAssertFalse(manager.profile.automatic)
        manager.setEnabled(false)
        manager.disconnectForBackground()
        manager.reconnectForForeground()
        XCTAssertNil(ForumNetwork.shared.current.tunnel)
        XCTAssertFalse(ForumNetwork.shared.current.blocked)
    }
    func testVLESSInputAndUnsupportedProfiles() throws {
        let one = "vless://\(id)@node.example:443?security=tls&type=ws&path=%2Fv#Hong%20Kong"
        let data = Data((one + "\n" + one + "\nvmess://ignore").utf8).base64EncodedString()
        let nodes = try ForumNode.parse(data)
        XCTAssertEqual(nodes.map(\.name), ["Hong Kong"])
        XCTAssertTrue(nodes[0].profile.contains("/v"))
        XCTAssertThrowsError(try ForumNode.parse("vless://invalid@node.example:443"))
        XCTAssertThrowsError(try ForumNode.parse(one.replacingOccurrences(of: "tls", with: "reality")))
        XCTAssertThrowsError(try ForumNode.parse("https://private.example/\(id)"))
    }
    func testNodeSelectionAvoidsFlappingAndFailedHosts() {
        XCTAssertEqual(NodeChoice.pick([0: 600, 1: 515], current: 0), 0)
        XCTAssertEqual(NodeChoice.pick([0: 600, 1: 200, 2: -1], current: 0), 1)
        XCTAssertEqual(NodeChoice.pick([0: 80, 1: 260], current: 0, failed: true), 1)
        XCTAssertNil(NodeChoice.pick([0: -1, 1: -1], current: 0))
        let batch = NodeChoice.candidates(count: 20, selected: 4, previous: [1: 80, 2: 140, 3: -1], offset: 9)
        XCTAssertEqual(batch, [4, 1, 2, 9, 10])
    }
    @MainActor
    func testSlowRouteChangesAfterSecondBatchAndManualLockPersists() async {
        let old = ForumNetwork.shared.current
        defer { ForumNetwork.shared.install(old) }
        let manager = NodeManager(testScores: [0: -1, 1: -1, 2: -1, 3: -1, 4: -1, 5: 670, 6: 920])
        let links = (0..<7).map { "vless://\(id)@node\($0).example:443?security=tls#Node\($0)" }
        await manager.importNodes(links.joined(separator: "\n"))
        XCTAssertEqual(manager.profile.selected, 5)
        XCTAssertNil(ForumNetwork.shared.current.tunnel)
        _ = try? manager.fallback(after: ForumNetwork.shared.current)
        let first = ForumNetwork.shared.current
        manager.testScores[6] = 125
        await manager.recover(first, failed: false)
        XCTAssertEqual(manager.profile.selected, 6)
        XCTAssertFalse(first === ForumNetwork.shared.current)
        manager.select(5)
        await manager.recover(ForumNetwork.shared.current, failed: true)
        XCTAssertFalse(manager.automatic)
        XCTAssertEqual(manager.profile.selected, 5)
    }
    func testMediaIsLocalAndAuthenticated() throws {
        let node = try XCTUnwrap(ForumNode.parse("vless://\(id)@127.0.0.1:9999?security=none").first)
        let tunnel = try ForumTunnel(node: node)
        let route = ForumRoute(tunnel: tunnel)
        let media = try XCTUnwrap(route.playbackURL(URL(string: "https://files.example/movie.m3u8")!))
        XCTAssertEqual(media.host, "127.0.0.1")
        XCTAssertEqual(media.pathExtension, "m3u8")
        XCTAssertFalse(media.absoluteString.contains(tunnel.password))
        XCTAssertNil(route.playbackURL(URL(string: "file:///private")!))
        XCTAssertEqual(route.api.configuration.proxyConfigurations.count, 1)
        XCTAssertEqual(route.api.configuration.proxyConfigurations.first?.allowFailover, false)
    }
    func testURLSessionReachesLocalVLESSPeer() async throws {
        let listening = expectation(description: "Local test peer started")
        let received = expectation(description: "Request reached peer over VLESS")
        received.assertForOverFulfill = false
        let listener = try NWListener(using: .tcp, on: .any)
        listener.stateUpdateHandler = { state in if case .ready = state { listening.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 22, maximumLength: 16384) { data, _, _, _ in
                if let data, data.count >= 22, data.first == 0, data[1] == 0x12, data[2] == 0x3e { received.fulfill() }
                connection.cancel()
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [listening], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)
        let node = try XCTUnwrap(ForumNode.parse("vless://\(id)@127.0.0.1:\(port)?security=none").first)
        let route = ForumRoute(tunnel: try ForumTunnel(node: node))
        var request = URLRequest(url: URL(string: "https://forum-test.invalid/api")!)
        request.timeoutInterval = 5
        _ = try? await route.api.data(for: request)
        await fulfillment(of: [received], timeout: 3)
        withExtendedLifetime(route) {}
    }
}
