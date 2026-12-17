import SwiftUI
import MultipeerConnectivity

@main struct TennisApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct GameState: Codable {
    var p = [[0.5, 0.88], [0.5, 0.12]]   // 0 = host, 1 = guest
    var bx = 0.5, by = 0.85, bz = 0.1
    var vx = 0.0, vy = 0.0, vz = 0.0
    var live = false
    var server = 0, hitter = 0, bounces = 0
    var points = [0, 0], games = [0, 0]
    var winner = -1
}

struct Msg: Codable {
    var state: GameState? = nil
    var pos: [Double]? = nil
    var swing: Double? = nil
}

final class Game: NSObject, ObservableObject {
    @Published var s = GameState()
    @Published var status = ""
    @Published var connected = false
    private(set) var isHost = true
    private let me = MCPeerID(displayName: UIDevice.current.name)
    private var session: MCSession!
    private var ad: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var timer: Timer?
    private var swings: [(aim: Double, t: Double)] = [(0, 0), (0, 0)]
    private var tick = 0

    var side: Int { isHost ? 0 : 1 }

    func start(host: Bool) {
        stop()
        isHost = host
        s = GameState()
        session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        if host {
            ad = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: nil, serviceType: "lob-tennis")
            ad?.delegate = self
            ad?.startAdvertisingPeer()
            status = "Waiting for the other phone..."
        } else {
            browser = MCNearbyServiceBrowser(peer: me, serviceType: "lob-tennis")
            browser?.delegate = self
            browser?.startBrowsingForPeers()
            status = "Looking for the host..."
        }
    }

    func stop() {
        timer?.invalidate()
        ad?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.delegate = nil
        session?.disconnect()
        connected = false
        status = ""
    }

    private func send(_ m: Msg, _ mode: MCSessionSendDataMode) {
        if let d = try? JSONEncoder().encode(m) {
            try? session.send(d, toPeers: session.connectedPeers, with: mode)
        }
    }

    // x and y are in court coordinates (0...1)
    func move(x: Double, y: Double) {
        let cx = min(max(x, 0), 1)
        let cy = side == 0 ? min(max(y, 0.55), 1) : min(max(y, 0), 0.45)
        s.p[side] = [cx, cy]
        if !isHost { send(Msg(pos: [cx, cy]), .unreliable) }
    }

    // aim: -1 (court left) ... 1 (court right)
    func swing(aim: Double) {
        if isHost { swings[0] = (aim, now()) }
        else { send(Msg(swing: aim), .reliable) }
    }

    func rematch() { if isHost { s = GameState() } }

    private func now() -> Double { Date().timeIntervalSinceReferenceDate }

    private func step() {
        guard s.winner < 0 else { broadcast(); return }
        let dt = 1.0 / 60.0
        for i in 0...1 where now() - swings[i].t < 0.35 {
            let dx = s.p[i][0] - s.bx, dy = s.p[i][1] - s.by
            let canHit = s.live ? s.hitter != i && s.bz < 0.4 : s.server == i
            if canHit && (!s.live || (abs(dx) < 0.16 && abs(dy) < 0.12)) {
                hit(by: i, aim: swings[i].aim)
                swings[i].t = 0
            }
        }
        if !s.live {
            let i = s.server
            s.bx = s.p[i][0]
            s.by = s.p[i][1] + (i == 0 ? -0.03 : 0.03)
            s.bz = 0.1
        } else {
            s.bx += s.vx * dt
            s.by += s.vy * dt
            s.vz -= 1.6 * dt
            s.bz += s.vz * dt
            if s.bz <= 0 && s.vz < 0 {
                s.bz = 0
                s.vz = -s.vz * 0.7
                s.bounces += 1
                if s.bounces == 1 {
                    let inX = s.bx >= 0.1 && s.bx <= 0.9
                    let inY = s.hitter == 0 ? (s.by >= 0.08 && s.by < 0.5) : (s.by > 0.5 && s.by <= 0.92)
                    if !(inX && inY) { point(to: 1 - s.hitter) }
                } else {
                    point(to: s.hitter)
                }
            } else if s.by < -0.1 || s.by > 1.1 {
                point(to: s.bounces > 0 ? s.hitter : 1 - s.hitter)
            }
        }
        broadcast()
    }

    private func broadcast() {
        tick += 1
        if tick % 2 == 0 { send(Msg(state: s), .unreliable) }
    }

    private func hit(by i: Int, aim: Double) {
        let tx = 0.5 + aim * 0.43 + Double.random(in: -0.02...0.02)
        let ty = i == 0 ? Double.random(in: 0.14...0.3) : Double.random(in: 0.7...0.86)
        let t = 1.15
        s.vx = (tx - s.bx) / t
        s.vy = (ty - s.by) / t
        s.vz = (0.8 * t * t - s.bz) / t
        s.hitter = i
        s.bounces = 0
        s.live = true
    }

    private func point(to w: Int) {
        s.live = false
        s.points[w] += 1
        if s.points[w] >= 4 && s.points[w] - s.points[1 - w] >= 2 {
            s.points = [0, 0]
            s.games[w] += 1
            s.server = 1 - s.server
            if s.games[w] == 4 { s.winner = w }
        }
    }

    var score: String {
        let a = s.points[side], b = s.points[1 - side]
        let names = ["0", "15", "30", "40"]
        var pts: String
        if a >= 3 && b >= 3 {
            pts = a == b ? "Deuce" : (a > b ? "Your advantage" : "Their advantage")
        } else {
            pts = "\(names[min(a, 3)]) - \(names[min(b, 3)])"
        }
        return "Games \(s.games[side])-\(s.games[1 - side])   \(pts)"
    }
}

extension Game: MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard session === self.session else { return }
            if state == .connected {
                self.connected = true
                if self.isHost {
                    self.timer?.invalidate()
                    self.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.step() }
                }
            } else if state == .notConnected {
                self.stop()
                self.status = "Disconnected. Try again."
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let m = try? JSONDecoder().decode(Msg.self, from: data) else { return }
        DispatchQueue.main.async {
            if self.isHost {
                if let p = m.pos { self.s.p[1] = p }
                if let a = m.swing { self.swings[1] = (a, self.now()) }
            } else if var new = m.state {
                new.p[1] = self.s.p[1]   // keep my own movement instant
                self.s = new
            }
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        invitationHandler(session.connectedPeers.isEmpty, session)
    }

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        browser.invitePeer(peerID, to: session, withContext: nil, timeout: 15)
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
}

struct ContentView: View {
    @StateObject private var g = Game()
    @State private var dragStart: [Double]? = nil

    var body: some View {
        ZStack {
            Color(red: 0.1, green: 0.35, blue: 0.2).ignoresSafeArea()
            if g.connected { court } else { menu }
        }
        .foregroundColor(.white)
    }

    var menu: some View {
        VStack(spacing: 24) {
            Text("Airplane Tennis").font(.largeTitle.bold())
            Button("Host game") { g.start(host: true) }
            Button("Join game") { g.start(host: false) }
            Text(g.status)
        }
        .font(.title2)
    }

    var court: some View {
        VStack {
            Text(g.score).font(.headline)
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let flip = g.side == 1
                let pt: (Double, Double) -> CGPoint = { x, y in
                    CGPoint(x: (flip ? 1 - x : x) * w, y: (flip ? 1 - y : y) * h)
                }
                ZStack {
                    Rectangle().fill(Color.blue.opacity(0.7))
                        .frame(width: w * 0.8, height: h * 0.84)
                        .position(x: w / 2, y: h / 2)
                    Rectangle().frame(width: w * 0.86, height: 4).position(x: w / 2, y: h / 2)
                    ForEach(0..<2, id: \.self) { i in
                        Circle().fill(i == g.side ? Color.orange : Color.red)
                            .frame(width: 40, height: 40)
                            .position(pt(g.s.p[i][0], g.s.p[i][1]))
                    }
                    Circle().fill(Color.black.opacity(0.35))
                        .frame(width: 12, height: 12)
                        .position(pt(g.s.bx, g.s.by))
                    Circle().fill(Color.yellow)
                        .frame(width: 14 + g.s.bz * 20, height: 14 + g.s.bz * 20)
                        .position(pt(g.s.bx, g.s.by))
                        .offset(y: -g.s.bz * 80)
                    if g.s.winner >= 0 {
                        VStack(spacing: 16) {
                            Text(g.s.winner == g.side ? "You win!" : "You lose").font(.largeTitle.bold())
                            if g.isHost { Button("Rematch") { g.rematch() }.font(.title2) }
                        }
                    } else if !g.s.live && g.s.server == g.side {
                        Text("Flick to serve").position(x: w / 2, y: h * 0.62)
                    }
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let start = dragStart ?? g.s.p[g.side]
                        dragStart = start
                        let sign = flip ? -1.0 : 1.0
                        g.move(x: start[0] + sign * v.translation.width / w * 1.3,
                               y: start[1] + sign * v.translation.height / h * 1.3)
                    }
                    .onEnded { v in
                        dragStart = nil
                        let dx = v.predictedEndTranslation.width - v.translation.width
                        let dy = v.predictedEndTranslation.height - v.translation.height
                        let len = (dx * dx + dy * dy).squareRoot()
                        if len > 40 { g.swing(aim: (flip ? -1 : 1) * dx / len) }
                    })
            }
        }
    }
}
