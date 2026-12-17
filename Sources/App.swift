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
    var rally = 0, scorer = -1
    var out = false
    var racket = [Int.random(in: 0..<5), Int.random(in: 0..<5)]
    var rolls = [2, 2], saves = [3, 3]
    var ready = [false, false]
    var started = false
    var ax = 0.0
}

struct Msg: Codable {
    var state: GameState? = nil
    var pos: [Double]? = nil
    var act: Int? = nil
    var n: Int? = nil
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
    private var pause = 0
    private(set) var solo = false
    private var cpuOffset = 0.0
    private var tick = 0
    private var lastN = 0
    private var remote: [Double]? = nil

    var side: Int { isHost ? 0 : 1 }

    func start(host: Bool) {
        stop()
        isHost = host
        s = GameState()
        lastN = 0
        remote = nil
        session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .none)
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

    func practice() {
        stop()
        solo = true
        isHost = true
        remote = nil
        pause = 0
        s = GameState()
        s.ready[1] = true
        connected = true
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // computer opponent: limited speed, so wide shots can beat it
    private func cpu() {
        var x = 0.5, y = 0.12
        if s.live && s.hitter == 0 {
            if s.bounces == 0 {
                let t = (s.vz + (s.vz * s.vz + 3.2 * max(s.bz, 0)).squareRoot()) / 1.6
                x = s.bx + s.vx * t + 0.5 * s.ax * t * t
                y = s.by + s.vy * t - 0.04
            } else {
                x = s.bx + s.vx * 0.1
                y = s.by + s.vy * 0.1
            }
            x += cpuOffset
        }
        let dx = min(max(x, 0), 1) - s.p[1][0], dy = min(max(y, 0), 0.45) - s.p[1][1]
        let d = (dx * dx + dy * dy).squareRoot()
        let k = d > 0.008 ? 0.008 / d : 1
        s.p[1] = [s.p[1][0] + dx * k, s.p[1][1] + dy * k]
        if s.started && !s.live && s.server == 1 && s.winner < 0 { act(1, 1) }
    }

    func stop() {
        solo = false
        timer?.invalidate()
        ad?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.delegate = nil
        session?.disconnect()
        connected = false
        status = ""
    }

    private func send(_ m: Msg, _ mode: MCSessionSendDataMode) {
        if !solo, let d = try? JSONEncoder().encode(m) {
            try? session.send(d, toPeers: session.connectedPeers, with: mode)
        }
    }

    // x and y are in court coordinates (0...1)
    func move(x: Double, y: Double) {
        let cx = min(max(x, 0), 1)
        let cy = side == 0 ? min(max(y, 0.55), 1) : min(max(y, 0), 0.45)
        s.p[side] = [cx, cy]
    }

    // serve, or start a rematch
    func tap() {
        command(1) }
    func roll() { command(2) }
    func ready() { command(3) }

    private func command(_ c: Int) {
        if isHost { act(0, c) } else { send(Msg(act: c), .reliable) }
    }

    private func act(_ i: Int, _ c: Int) {
        if c == 2 {
            if !s.started && !s.ready[i] && s.rolls[i] > 0 {
                s.rolls[i] -= 1
                s.racket[i] = (s.racket[i] + Int.random(in: 1..<5)) % 5
            }
        } else if c == 3 {
            s.ready[i] = true
            s.started = s.ready[0] && s.ready[1]
        } else if s.winner >= 0 {
            s = GameState()
            s.ready[1] = solo
        }
        else if s.started && !s.live && s.server == i && pause == 0 {
            s.rally = 0
            s.scorer = -1
            hit(by: i, aim: Double.random(in: -0.6...0.6))
        }
    }

    private func step() {
        tick += 1
        let dt = 1.0 / 60.0
        // glide the other player toward their latest position
        if let t = remote {
            let o = 1 - side
            s.p[o] = [s.p[o][0] + (t[0] - s.p[o][0]) * 0.4, s.p[o][1] + (t[1] - s.p[o][1]) * 0.4]
        }
        if !isHost {
            if s.live { predict(dt) }
            if tick % 2 == 0 { send(Msg(pos: s.p[1]), .unreliable) }
            return
        }
        guard s.winner < 0 else { broadcast(); return }
        if solo { cpu() }
        if pause > 0 { pause -= 1 }
        if s.live && s.bz < 0.45 {
            let i = 1 - s.hitter
            let dx = s.bx - s.p[i][0], dy = s.by - s.p[i][1]
            // just get there; where the ball meets the racket sets the angle
            let near = abs(dx) < 0.14
            // Guardian: a few full-width saves per match
            let save = !near && s.racket[i] == 0 && s.saves[i] > 0 && s.bz < 0.2 && s.vz < 0
            if abs(dy) < 0.06 && (near || save) {
                if save { s.saves[i] -= 1 }
                hit(by: i, aim: min(max(dx / 0.11, -1), 1))
            }
        }
        if !s.live {
            let i = s.server
            s.bx = s.p[i][0]
            s.by = s.p[i][1] + (i == 0 ? -0.03 : 0.03)
            s.bz = 0.1
        } else {
            s.vx += s.ax * dt; s.bx += s.vx * dt
            s.by += s.vy * dt
            s.vz -= 1.6 * dt
            s.bz += s.vz * dt
            if s.bz <= 0 && s.vz < 0 {
                s.bz = 0
                s.vz = -s.vz * 0.7
                s.bounces += 1
                s.ax = 0
                if s.bounces == 1 {
                    let inX = s.bx >= 0.1 && s.bx <= 0.9
                    let inY = s.hitter == 0 ? (s.by >= 0.08 && s.by < 0.5) : (s.by > 0.5 && s.by <= 0.92)
                    if !(inX && inY) { point(to: 1 - s.hitter, out: true) }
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
        if tick % 2 == 0 { send(Msg(state: s, n: tick), .unreliable) }
    }

    // guest: keep the ball moving between updates from the host
    private func predict(_ dt: Double) {
        s.vx += s.ax * dt; s.bx += s.vx * dt
        s.by += s.vy * dt
        s.vz -= 1.6 * dt
        s.bz += s.vz * dt
        if s.bz < 0 { s.ax = 0; s.bz = 0; s.vz = -s.vz * 0.7 }
    }

    private func hit(by i: Int, aim: Double) {
        let tx = 0.5 + aim * 0.38 + Double.random(in: -0.035...0.035)
        var ty = i == 0 ? Double.random(in: 0.14...0.3) : Double.random(in: 0.7...0.86)
        var t = max(0.85, 1.35 - Double(s.rally) * 0.03)
        let k = s.racket[i]
        if k == 1 { t *= 0.75 }                                   // Cannon
        if k == 4 { ty = i == 0 ? 0.4 : 0.6 }                     // Feather
        s.ax = k == 2 ? (tx > 0.5 ? -1.1 : 1.1) : 0               // Banana
        s.rally += 1
        cpuOffset = Double.random(in: -0.1...0.1)
        s.vx = (tx - s.bx) / t - 0.5 * s.ax * t
        s.vy = (ty - s.by) / t
        s.vz = (0.8 * t * t - s.bz) / t
        s.hitter = i
        s.bounces = 0
        s.live = true
    }

    private func point(to w: Int, out: Bool = false) {
        s.live = false
        s.ax = 0
        s.scorer = w
        s.out = out
        pause = 50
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
                self.timer?.invalidate()
                let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.step() }
                RunLoop.main.add(t, forMode: .common)
                self.timer = t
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
                if let p = m.pos { self.remote = p }
                if let c = m.act { self.act(1, c) }
            } else if var new = m.state, let n = m.n, n > self.lastN {
                self.lastN = n
                self.remote = new.p[0]
                new.p[0] = self.s.p[0]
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

func rgb(_ h: Int) -> Color {
    Color(red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255)
}
let night = rgb(0x2B1B33), clay = rgb(0xC65D3B), cream = rgb(0xF6E7CB)
let sun = rgb(0xF2A541), lime = rgb(0xE4F26A), teal = rgb(0x3E8E8C)

func serif(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .serif).italic() }

struct Pill: ButtonStyle {
    var fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(serif(22)).foregroundColor(night)
            .frame(width: 230, height: 58).background(Capsule().fill(fill))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}

let rackets: [(name: String, power: String, color: Int, w: CGFloat, h: CGFloat)] = [
    ("Guardian", "Never miss: 3 full-width saves per match", 0x6FC3DF, 30, 30),
    ("Cannon", "Power: every shot flies faster", 0xD7263D, 22, 34),
    ("Banana", "Curve: your shots bend in the air", 0xFFE135, 16, 38),
    ("Ghost", "Vanish: the ball disappears near the net", 0xEDEBFF, 26, 28),
    ("Feather", "Drop shot: the ball lands just past the net", 0x9BE564, 20, 26)
]

func drawRacket(_ c: GraphicsContext, _ k: Int, _ p: CGPoint) {
    let r = rackets[k]
    let head = CGRect(x: p.x - r.w / 2, y: p.y - r.h / 2, width: r.w, height: r.h)
    let shape = k == 1 ? Path(roundedRect: head, cornerRadius: 6) : Path(ellipseIn: head)
    var lines = Path()
    lines.move(to: CGPoint(x: p.x, y: head.minY)); lines.addLine(to: CGPoint(x: p.x, y: head.maxY))
    lines.move(to: CGPoint(x: head.minX, y: p.y)); lines.addLine(to: CGPoint(x: head.maxX, y: p.y))
    let handle = CGRect(x: p.x - 2.5, y: head.maxY, width: 5, height: 14)
    c.fill(Path(handle), with: .color(rgb(r.color)))
    c.fill(shape, with: .color(rgb(r.color).opacity(k == 3 ? 0.35 : 0.25)))
    c.stroke(lines, with: .color(cream.opacity(0.7)), lineWidth: 1)
    c.stroke(shape, with: .color(rgb(r.color)), style: StrokeStyle(lineWidth: 3, dash: k == 3 ? [4, 3] : []))
}

struct SunDisk: View {
    var body: some View {
        VStack(spacing: 0) {
            sun.frame(height: 78)
            ForEach([14, 11, 8, 5], id: \.self) { h in
                Color.clear.frame(height: CGFloat(18 - h))
                sun.frame(height: CGFloat(h))
            }
        }
        .frame(width: 160)
        .clipShape(Circle())
    }
}

struct ContentView: View {
    @StateObject private var g = Game()
    @State private var dragStart: [Double]? = nil

    var body: some View {
        ZStack {
            night.ignoresSafeArea()
            if g.connected { match } else { menu }
        }
        .foregroundColor(cream)
        .preferredColorScheme(.dark)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: g.s.rally) { n in
            if n > 0 { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        }
    }

    var menu: some View {
        VStack(spacing: 22) {
            SunDisk()
            VStack(spacing: -6) {
                Text("Last Set").font(serif(54))
                Text("TENNIS AT ALTITUDE").font(.caption.weight(.bold)).tracking(5).foregroundColor(sun)
            }
            .padding(.bottom, 24)
            Button("Practice solo") { g.practice() }.buttonStyle(Pill(fill: lime))
            Button("Host a match") { g.start(host: true) }.buttonStyle(Pill(fill: sun))
            Button("Join a match") { g.start(host: false) }.buttonStyle(Pill(fill: cream))
            Text(g.status).font(.system(.callout, design: .serif)).frame(height: 24)
        }
    }

    func board(_ name: String, _ i: Int, _ color: Color) -> some View {
        let a = g.s.points[i], b = g.s.points[1 - i]
        let pts: String = a >= 3 && b >= 3 ? (a > b ? "Ad" : "40") : ["0", "15", "30", "40"][min(a, 3)]
        return HStack {
            Circle().fill(color).frame(width: 12, height: 12)
            Text(name).font(serif(18))
            if g.s.server == i { Circle().fill(lime).frame(width: 7, height: 7) }
            Spacer()
            Text("\(g.s.games[i])").font(serif(22)).foregroundColor(sun).frame(width: 36)
            Text(pts).font(serif(22)).foregroundColor(night)
                .frame(width: 48, height: 30).background(RoundedRectangle(cornerRadius: 6).fill(cream))
        }
    }

    var banner: String {
        let s = g.s
        if !s.started { return "Pick your racket" }
        if s.winner >= 0 { return s.winner == g.side ? "You win! Tap to replay" : "They win. Tap to replay" }
        if s.live { return s.rally >= 4 ? "Rally \(s.rally)" : "" }
        let call = s.scorer < 0 ? "" : (s.out ? "Out! " : (s.scorer == g.side ? "Your point. " : "Their point. "))
        return call + (s.server == g.side ? "Tap to serve" : "Get ready")
    }

    var match: some View {
        VStack(spacing: 8) {
            board("You · " + rackets[g.s.racket[g.side]].name, g.side, sun)
            board((g.solo ? "CPU · " : "Them · ") + rackets[g.s.racket[1 - g.side]].name, 1 - g.side, teal)
            court
            HStack {
                Text(banner).font(serif(19))
                Spacer()
                Button("Leave") { g.stop() }.font(.footnote.bold()).foregroundColor(sun)
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 16)
    }

    var rollCard: some View {
        let me = g.side
        let k = rackets[g.s.racket[me]]
        return VStack(spacing: 12) {
            Text("Your racket").font(.caption.weight(.bold)).tracking(3).foregroundColor(sun)
            Canvas { c, size in
                var big = c
                big.translateBy(x: size.width / 2, y: size.height / 2)
                big.scaleBy(x: 3, y: 3)
                drawRacket(big, g.s.racket[me], .zero)
            }
            .frame(height: 130)
            Text(k.name).font(serif(30))
            Text(k.power).font(.system(.callout, design: .serif)).multilineTextAlignment(.center)
            if g.s.ready[me] {
                Text("Waiting for them...").font(serif(18))
            } else {
                Button("Roll (\(g.s.rolls[me]) left)") { g.roll() }.buttonStyle(Pill(fill: cream))
                    .disabled(g.s.rolls[me] == 0).opacity(g.s.rolls[me] == 0 ? 0.4 : 1)
                Button("Ready") { g.ready() }.buttonStyle(Pill(fill: sun))
            }
            Text("They have: \(rackets[g.s.racket[1 - me]].name)").font(.footnote)
        }
        .padding(20)
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 24).fill(night))
    }

    var court: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let flip = g.side == 1
            let s = g.s, me = g.side
            Canvas { c, _ in
                func pt(_ x: Double, _ y: Double) -> CGPoint {
                    CGPoint(x: (flip ? 1 - x : x) * w, y: (flip ? 1 - y : y) * h)
                }
                func dot(_ p: CGPoint, _ r: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
                func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ width: CGFloat) {
                    var p = Path()
                    p.move(to: pt(x1, y1))
                    p.addLine(to: pt(x2, y2))
                    c.stroke(p, with: .color(cream), lineWidth: width)
                }
                let area = CGRect(x: w * 0.1, y: h * 0.08, width: w * 0.8, height: h * 0.84)
                c.fill(Path(area), with: .color(clay))
                c.stroke(Path(area), with: .color(cream), lineWidth: 3)
                line(0.1, 0.29, 0.9, 0.29, 2)
                line(0.1, 0.71, 0.9, 0.71, 2)
                line(0.5, 0.29, 0.5, 0.71, 2)
                line(0.04, 0.5, 0.96, 0.5, 6)
                // where the ball will land
                // Ghost: the receiver loses sight of the ball near the net
                let hidden = s.live && s.racket[s.hitter] == 3 && s.hitter != me && s.by > 0.3 && s.by < 0.7
                if s.live && s.bounces == 0 && !hidden {
                    let t = (s.vz + (s.vz * s.vz + 3.2 * max(s.bz, 0)).squareRoot()) / 1.6
                    c.stroke(dot(pt(s.bx + s.vx * t + 0.5 * s.ax * t * t, s.by + s.vy * t), 14), with: .color(lime), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                for i in 0...1 {
                    let p = pt(s.p[i][0], s.p[i][1])
                    let reach = CGRect(x: p.x - w * 0.14, y: p.y - 7, width: w * 0.28, height: 14)
                    c.fill(Path(roundedRect: reach, cornerRadius: 7), with: .color(cream.opacity(0.35)))
                    drawRacket(c, s.racket[i], CGPoint(x: p.x + 24, y: p.y - 6))
                    c.fill(dot(p, 19), with: .color(i == me ? sun : teal))
                    c.stroke(dot(p, 19), with: .color(night), lineWidth: 3)
                }
                let ground = pt(s.bx, s.by)
                if hidden { return }
                c.fill(dot(ground, 6), with: .color(night.opacity(0.4)))
                let z = CGFloat(max(s.bz, 0))
                c.fill(dot(CGPoint(x: ground.x, y: ground.y - z * 60), 8 + z * 9), with: .color(lime))
            }
            .overlay { if !s.started { rollCard } }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let start = dragStart ?? g.s.p[me]
                    dragStart = start
                    let sign: Double = flip ? -1 : 1
                    g.move(x: start[0] + sign * Double(v.translation.width / w) * 1.4,
                           y: start[1] + sign * Double(v.translation.height / h) * 1.4)
                }
                .onEnded { v in
                    dragStart = nil
                    if abs(v.translation.width) + abs(v.translation.height) < 10 { g.tap() }
                })
        }
    }
}
