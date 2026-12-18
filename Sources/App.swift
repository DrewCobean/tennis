import SwiftUI
import MultipeerConnectivity
import CoreMotion
import AudioToolbox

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
    var racket = [Int.random(in: 0..<10), Int.random(in: 0..<10)]
    var rolls = [1, 1], saves = [3, 3]
    var ready = [false, false]
    var started = false
    var ax = 0.0
    var aim = [0.0, 0.0]
    var hat = [0, 0]
    var normal = false
    var zz = false, zig = 0.0
    var lx = 0.5, ly = 0.5
    var toss = false, serving = false, power = false
    var faults = 0, note = 0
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
    private var normalMode = false
    private var cpuSpeed = 0.008

    func rk(_ i: Int) -> Int { s.normal ? -1 : s.racket[i] }

    private func fresh() -> GameState {
        var n = GameState()
        n.hat = s.hat
        n.normal = normalMode
        if normalMode { n.started = true; n.ready = [true, true] } else { n.ready[1] = solo }
        return n
    }
    private let motion = CMMotionManager()
    private var tapTick = [-99, -99], tapped = [false, false], still = [0, 0]
    private var last = [[0.0, 0.0], [0.0, 0.0]]
    private var contact = -99, target = (0.5, 0.5)

    override init() {
        super.init()
        motion.startDeviceMotionUpdates()
    }

    // is player i serving from the right-hand half of the screen's court?
    func rightSide(_ i: Int) -> Bool { ((s.points[0] + s.points[1]) % 2 == 0) == (i == 0) }
    private var tick = 0
    private var lastN = 0
    private var remote: [Double]? = nil

    var side: Int { isHost ? 0 : 1 }

    func start(host: Bool, normal: Bool = false) {
        stop()
        isHost = host
        normalMode = normal
        s = fresh()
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

    func practice(normal: Bool = false, speed: Double = 0.008) {
        stop()
        solo = true
        isHost = true
        remote = nil
        pause = 0
        normalMode = normal
        cpuSpeed = speed
        s = fresh()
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
                x = s.lx
                y = s.ly - 0.04
            } else {
                x = s.bx + s.vx * 0.1
                y = s.by + s.vy * 0.1
            }
            x += cpuOffset
        }
        let dx = min(max(x, 0), 1) - s.p[1][0], dy = min(max(y, 0), 0.45) - s.p[1][1]
        let d = (dx * dx + dy * dy).squareRoot()
        let k = d > cpuSpeed ? cpuSpeed / d : 1
        s.p[1] = [s.p[1][0] + dx * k, s.p[1][1] + dy * k]
        if s.started && !s.live && s.server == 1 && (!s.toss || s.vz < Double.random(in: -0.1...0.2)) { act(1, 1) }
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
        if !s.live && s.server == side {   // serve from behind the baseline
            let half = rightSide(side) ? min(max(cx, 0.52), 0.78) : min(max(cx, 0.22), 0.48)
            s.p[side] = [half, side == 0 ? 0.94 : 0.06]
        } else { s.p[side] = [cx, cy] }
    }

    // serve, or start a rematch
    func tap() {
        command(1) }
    func roll() { command(2) }
    func ready() { command(3) }
    func wear(_ hat: Int) { command(10 + hat) }

    private func command(_ c: Int) {
        if isHost { act(0, c) } else { send(Msg(act: c), .reliable) }
    }

    private func act(_ i: Int, _ c: Int) {
        if c >= 10 { s.hat[i] = c - 10 }
        else if c == 2 {
            if !s.started && !s.ready[i] && s.rolls[i] > 0 {
                s.rolls[i] -= 1
                s.racket[i] = (s.racket[i] + Int.random(in: 1..<10)) % 10
            }
        } else if c == 3 {
            s.ready[i] = true
            s.started = s.ready[0] && s.ready[1]
        } else if s.winner >= 0 {
            s = fresh()
        } else if s.live {
            if s.hitter != i && !tapped[i] {           // only the first tap counts
                tapped[i] = true
                tapTick[i] = tick
            } else if s.hitter == i && tick - contact <= 5 && !s.power && !s.serving {
                s.power = true                          // a hair late still counts
                launch(target.0, target.1, 0.85)
            }
        } else if s.started && s.server == i && pause == 0 {
            if !s.toss {
                s.toss = true
                s.note = 0
                s.bz = 0.12
                s.vz = 0.75
            } else { serve(i) }
        }
    }

    private func launch(_ tx: Double, _ ty: Double, _ t: Double) {
        target = (tx, ty)
        s.lx = tx
        s.ly = ty
        if s.zz { s.zig = t / 2 }   // Lightning: the curve flips halfway
        s.vx = (tx - s.bx) / t - (s.zz ? s.ax * t / 4 : 0.5 * s.ax * t)
        s.vy = (ty - s.by) / t
        s.vz = (0.8 * t * t - s.bz) / t
    }

    // tap at the top of the toss for a fast, accurate serve
    private func serve(_ i: Int) {
        let off = abs(s.vz)
        let miss = off < 0.12 ? 0.015 : (off < 0.4 ? 0.04 : 0.11)
        var tx = (rightSide(i) ? 0.35 : 0.65) + s.aim[i] * 0.17 + Double.random(in: -miss...miss)
        var depth = 0.15 + Double.random(in: -miss...miss)
        if rk(i) == 6 {   // Safety racket: always in the box
            let c = rightSide(i) ? 0.35 : 0.65
            tx = min(max(tx, c - 0.12), c + 0.12)
            depth = min(max(depth, 0.1), 0.2)
        }
        s.power = off < 0.12 || rk(i) == 1
        s.toss = false
        s.serving = true
        start(i)
        s.ax = rk(i) == 2 ? (tx > 0.5 ? -0.5 : 0.5) : 0
        launch(tx, i == 0 ? 0.5 - depth : 0.5 + depth, s.power ? 0.8 : 1.05)
    }

    private func start(_ i: Int) {
        s.hitter = i
        s.bounces = 0
        s.live = true
        s.zz = false
        s.rally += 1
        tapped = [false, false]
        contact = tick
        cpuOffset = Double.random(in: -0.1...0.1)
        if solo { s.aim[1] = Double.random(in: -0.85...0.85) }
    }

    private func step() {
        tick += 1
        let dt = 1.0 / 60.0
        let g = motion.deviceMotion?.gravity.x ?? 0
        s.aim[side] = min(max(g / 0.35, -1), 1) * (side == 0 ? 1 : -1)
        if let t = remote {
            let o = 1 - side
            s.p[o] = [s.p[o][0] + (t[0] - s.p[o][0]) * 0.4, s.p[o][1] + (t[1] - s.p[o][1]) * 0.4]
        }
        if !isHost {
            if s.live { predict(dt) }
            if s.toss { s.vz -= 1.6 * dt; s.bz += s.vz * dt }
            if tick % 2 == 0 { send(Msg(pos: [s.p[1][0], s.p[1][1], s.aim[1]]), .unreliable) }
            return
        }
        guard s.winner < 0 else { broadcast(); return }
        if solo { cpu() }
        if pause > 0 { pause -= 1 }
        for i in 0...1 {
            still[i] = abs(s.p[i][0] - last[i][0]) + abs(s.p[i][1] - last[i][1]) < 0.006 ? still[i] + 1 : 0
            last[i] = s.p[i]
        }
        if !s.live {
            let i = s.server
            let x = s.p[i][0]
            s.p[i] = [rightSide(i) ? min(max(x, 0.52), 0.78) : min(max(x, 0.22), 0.48), i == 0 ? 0.94 : 0.06]
            s.bx = s.p[i][0]
            s.by = s.p[i][1] + (i == 0 ? -0.02 : 0.02)
            if s.toss {
                s.vz -= 1.6 * dt
                s.bz += s.vz * dt
                if s.bz < 0.05 { s.toss = false }   // let it drop, toss again
            } else { s.bz = 0.1 }
        } else {
            predictMove(dt)
            if s.bz <= 0 && s.vz < 0 {
                s.bz = 0
                s.vz = -s.vz * 0.7
                s.bounces += 1
                s.ax = 0
                if s.bounces == 1 {
                    let up = s.hitter == 0
                    let inY = up ? (s.by >= 0.08 && s.by < 0.5) : (s.by > 0.5 && s.by <= 0.92)
                    if s.serving {
                        let inBox = rightSide(s.hitter) ? (s.bx >= 0.2 && s.bx <= 0.5) : (s.bx >= 0.5 && s.bx <= 0.8)
                        if !(inBox && inY && abs(s.by - 0.5) <= 0.21) { fault() }
                        else { s.faults = 0 }
                    } else if !(inY && s.bx >= 0.2 && s.bx <= 0.8) { point(to: 1 - s.hitter, note: 3) }
                } else { point(to: s.hitter) }
            } else if s.by < -0.1 || s.by > 1.1 {
                if s.bounces > 0 { point(to: s.hitter) }
                else if s.serving { fault() }
                else { point(to: 1 - s.hitter, note: 3) }
            }
            receive()
        }
        broadcast()
    }

    private func predictMove(_ dt0: Double) {
        // Frost: the ball moves slowly on the Frost player's side of the net
        let r = 1 - s.hitter
        let slow = rk(r) == 0 && s.bounces < 2 && (r == 0 ? s.by > 0.5 : s.by < 0.5)
        let dt = slow ? dt0 * 0.6 : dt0
        if s.zz && s.zig > 0 {
            s.zig -= dt
            if s.zig <= 0 { s.ax = -s.ax }
        }
        s.vx += s.ax * dt
        s.bx += s.vx * dt
        s.by += s.vy * dt
        s.vz -= 1.6 * dt
        s.bz += s.vz * dt
    }

    private func receive() {
        let i = 1 - s.hitter
        guard s.live, s.bz < 0.45, !(s.serving && s.bounces == 0) else { return }
        let past = i == 0 ? s.by - s.p[i][1] : s.p[i][1] - s.by
        let dx = abs(s.bx - s.p[i][0])
        let near = dx < (rk(i) == 8 ? 0.18 : 0.11)
        let save = false
        guard past > -0.012 && past < 0.05 && (near || save) else { return }
        if save { s.saves[i] -= 1 }
        let perfect = tapped[i] && tick - tapTick[i] <= 9       // about 150 ms
        let set = dx < 0.03 && still[i] >= 15                    // there early, dead centre
        let stretched = dx > 0.08
        s.power = perfect || set || rk(i) == 1
        s.serving = false
        start(i)
        let k = rk(i)
        let miss = stretched ? 0.11 : 0.02
        var tx = 0.5 + s.aim[i] * 0.36 + Double.random(in: -miss...miss)
        var depth = Double.random(in: 0.22...0.36) + (stretched ? Double.random(in: -0.05...0.1) : 0)
        if k == 6 { tx = min(max(tx, 0.25), 0.75); depth = min(depth, 0.38) }   // Safety
        var t = max(0.95, 1.35 - Double(s.rally) * 0.025)
        if s.power { t *= 0.72 }
        s.ax = k == 2 ? (tx > 0.5 ? -1.1 : 1.1) : 0
        if k == 4 { s.zz = true; s.ax = Bool.random() ? 1.8 : -1.8 }
        launch(tx, i == 0 ? 0.5 - depth : 0.5 + depth, t)
    }

    private func broadcast() {
        if tick % 2 == 0 { send(Msg(state: s, n: tick), .unreliable) }
    }

    // guest: keep the ball moving between updates from the host
    private func predict(_ dt: Double) {
        predictMove(dt)
        if s.bz < 0 { s.ax = 0; s.bz = 0; s.vz = -s.vz * 0.7 }
    }

    private func fault() {
        s.faults += 1
        if s.faults >= 2 { point(to: 1 - s.hitter, note: 2) }
        else {
            s.live = false
            s.ax = 0
            s.note = 1
            s.scorer = -1
            pause = 40
        }
    }

    private func point(to w: Int, note: Int = 0) {
        s.live = false
        s.ax = 0
        s.faults = 0
        s.rally = 0
        s.scorer = w
        s.note = note
        pause = 50
        s.points[w] += 1
        s.server = (s.points[0] + s.points[1]) / 2 % 2
        if s.points[w] == 5 { s.winner = w }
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
                if let p = m.pos { self.remote = p; self.s.aim[1] = p[2] }
                if let c = m.act { self.act(1, c) }
            } else if var new = m.state, let n = m.n, n > self.lastN {
                self.lastN = n
                self.remote = new.p[0]
                new.p[0] = self.s.p[0]
                new.aim[1] = self.s.aim[1]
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

let rackets: [(name: String, power: String, icon: String)] = [
    ("Frost Racket", "Balls slow down on your side of the net", "❄️"),
    ("Power Racket", "Every shot is a power shot", "🍳"),
    ("Curved Racket", "Shots bend in the air", "🍌"),
    ("Ghost Racket", "The ball vanishes near the net", "👻"),
    ("Lightning Racket", "Your shots zig-zag through the air", "⚡"),
    ("Ultralight", "You move much faster", "🦋"),
    ("Safety Racket", "Your shots never go out", "🛟"),
    ("Psychic Racket", "See where their shot will land, before they hit", "🔮"),
    ("Long Racket", "Much longer reach", "🥖"),
    ("Scope Racket", "See exactly where your shot will land", "🔭")
]

func drawRacket(_ c: GraphicsContext, _ k: Int, _ p: CGPoint) {
    if k < 0 {   // standard racket
        var f = Path(ellipseIn: CGRect(x: p.x - 11, y: p.y - 16, width: 22, height: 30))
        f.move(to: CGPoint(x: p.x - 9, y: p.y + 24)); f.addLine(to: CGPoint(x: p.x, y: p.y + 14))
        c.stroke(f, with: .color(cream), lineWidth: 3)
        return
    }
    var grip = Path()
    grip.move(to: CGPoint(x: p.x - 9, y: p.y + 24))
    grip.addLine(to: CGPoint(x: p.x, y: p.y + 6))
    c.stroke(grip, with: .color(night), style: StrokeStyle(lineWidth: 7, lineCap: .round))
    c.draw(Text(rackets[k].icon).font(.system(size: 32)), at: p)
}

// (name, wins needed); the first character of each hat is what gets drawn
let hats: [(String, Int)] = [("  No hat", 0), ("🧢 Cap", 1), ("🎀 Bow", 2), ("🎩 Top hat", 4), ("👑 Crown", 8)]
let courts: [(name: String, need: Int, color: Int)] = [
    ("Clay", 0, 0xC65D3B), ("Grass", 3, 0x4C8C4A), ("Hard court", 6, 0x2F6DB0), ("Midnight", 10, 0x171A3A)]
let balls: [(name: String, need: Int, color: Int)] = [
    ("Classic", 0, 0xE4F26A), ("Bubblegum", 3, 0xFF8AC4), ("Snowball", 5, 0xFFFFFF), ("Gold", 12, 0xFFD24A)]

struct TapPad: View {
    let action: () -> Void
    @State private var down = false
    var body: some View {
        Text("TAP").font(serif(24)).foregroundColor(night)
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 18).fill(down ? lime : sun))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; action() } }
                .onEnded { _ in down = false })
    }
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
    @AppStorage("wins") private var wins = 0
    @AppStorage("hat") private var hat = 0
    @AppStorage("courtSkin") private var courtSkin = 0
    @AppStorage("ballSkin") private var ballSkin = 0
    @State private var locker = false
    @State private var help = false
    @AppStorage("wild") private var wild = true
    @AppStorage("diff") private var diff = 1
    @AppStorage("bestRally") private var bestRally = 0

    var body: some View {
        ZStack {
            night.ignoresSafeArea()
            if g.connected { match } else { menu }
        }
        .foregroundColor(cream)
        .preferredColorScheme(.dark)
        .onChange(of: g.connected) { on in if on { g.wear(hat) } }
        .onChange(of: g.s.winner) { w in if w == g.side { wins += 1 } }
        .sheet(isPresented: $locker) { lockerView }
        .sheet(isPresented: $help) { helpView }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: g.s.rally) { n in
            if n > 0 {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                AudioServicesPlaySystemSound(1104)
                if n > bestRally { bestRally = n }
            }
        }
    }

    var lockerView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Locker").font(serif(34))
                Text("Wins: \(wins)   Best rally: \(bestRally)").foregroundColor(sun)
                shelf("Hats", hats, $hat)
                shelf("Courts", courts.map { ($0.name, $0.need) }, $courtSkin)
                shelf("Balls", balls.map { ($0.name, $0.need) }, $ballSkin)
                Button("Done") { locker = false }.buttonStyle(Pill(fill: sun))
            }
            .padding(24)
        }
        .background(night.ignoresSafeArea())
        .foregroundColor(cream)
    }

    func shelf(_ title: String, _ items: [(String, Int)], _ pick: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(serif(20))
            ForEach(items.indices, id: \.self) { i in
                let open = wins >= items[i].1
                Button { pick.wrappedValue = i } label: {
                    HStack {
                        Text(items[i].0)
                        Spacer()
                        Text(!open ? "🔒 \(items[i].1) wins" : (pick.wrappedValue == i ? "✓" : ""))
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).stroke(pick.wrappedValue == i ? sun : cream.opacity(0.25)))
                }
                .disabled(!open).opacity(open ? 1 : 0.5)
            }
        }
    }

    var helpView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How to play").font(serif(32))
            Text("Drag to move. Tilt your phone to aim. The ball is hit automatically when it reaches you.")
            Text("Tap the TAP button just as the ball arrives for a power shot. Being set early and dead centre also gives one.")
            Text("Serve: tap to toss, tap again at the top. Hit diagonally into the box. Two faults lose the point.")
            Text("First to 5 points wins, and the serve changes every two points.")
            Text("Wild mode: roll a random racket with its own power. Normal mode: everyone plays with the same racket.")
            Button("Done") { help = false }.buttonStyle(Pill(fill: sun))
        }
        .padding(28)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(night.ignoresSafeArea())
        .foregroundColor(cream)
    }

    var menu: some View {
        ScrollView {
            VStack(spacing: 16) {
                SunDisk().scaleEffect(0.7).frame(height: 120)
                VStack(spacing: -6) {
                    Text("Last Set").font(serif(54))
                    Text("TENNIS AT ALTITUDE").font(.caption.weight(.bold)).tracking(5).foregroundColor(sun)
                }
                Picker("", selection: $wild) {
                    Text("Wild rackets").tag(true)
                    Text("Normal rackets").tag(false)
                }
                .pickerStyle(.segmented).frame(width: 280)
                Button("Practice solo") { g.practice(normal: !wild, speed: [0.006, 0.008, 0.011][diff]) }.buttonStyle(Pill(fill: lime))
                Button("CPU: " + ["Easy", "Medium", "Hard"][diff]) { diff = (diff + 1) % 3 }.font(.footnote.bold()).foregroundColor(lime)
                Button("Host a match") { g.start(host: true, normal: !wild) }.buttonStyle(Pill(fill: sun))
                Button("Join a match") { g.start(host: false) }.buttonStyle(Pill(fill: cream))
                HStack(spacing: 30) {
                    Button("Locker · \(wins) wins") { locker = true }
                    Button("How to play") { help = true }
                }
                .font(serif(17)).foregroundColor(sun)
                Text(g.status).font(.system(.callout, design: .serif)).frame(height: 24)
            }
            .padding(.vertical, 24)
        }
    }

    func board(_ name: String, _ i: Int, _ color: Color) -> some View {
        return HStack {
            Circle().fill(color).frame(width: 12, height: 12)
            Text(name).font(serif(18))
            if g.s.server == i { Circle().fill(lime).frame(width: 7, height: 7) }
            Spacer()
            Text("\(g.s.points[i])").font(serif(22)).foregroundColor(night)
                .frame(width: 48, height: 30).background(RoundedRectangle(cornerRadius: 6).fill(cream))
        }
    }

    var banner: String {
        let s = g.s
        if !s.started { return "Pick your racket" }
        if s.winner >= 0 { return s.winner == g.side ? "You win! Tap to replay" : "They win. Tap to replay" }
        if s.live { return s.power ? "Power shot!" : (s.rally >= 4 ? "Rally \(s.rally)" : "") }
        if s.note == 1 { return "Fault. Second serve" }
        let calls = ["", "", "Double fault! ", "Out! "]
        let call = s.scorer < 0 ? "" : calls[s.note] + (s.scorer == g.side ? "Your point. " : "Their point. ")
        return call + (s.server == g.side ? (s.toss ? "Tap at the top!" : "Tap to toss") : "")
    }

    var match: some View {
        VStack(spacing: 8) {
            board("You · " + rackets[g.s.racket[g.side]].name, g.side, sun)
            board((g.solo ? "CPU · " : "Them · ") + rackets[g.s.racket[1 - g.side]].name, 1 - g.side, teal)
            court
            TapPad { g.tap() }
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
                c.fill(Path(area), with: .color(rgb(courts[courtSkin].color)))
                c.stroke(Path(area), with: .color(cream), lineWidth: 3)
                line(0.2, 0.08, 0.2, 0.92, 3)
                line(0.8, 0.08, 0.8, 0.92, 3)
                line(0.2, 0.29, 0.8, 0.29, 2)
                line(0.2, 0.71, 0.8, 0.71, 2)
                line(0.5, 0.29, 0.5, 0.71, 2)
                line(0.04, 0.5, 0.96, 0.5, 6)
                // where the ball will land
                // Ghost: the receiver loses sight of the ball near the net
                let hidden = s.live && g.rk(s.hitter) == 3 && s.hitter != me && s.by > 0.3 && s.by < 0.7
                if s.live && s.bounces == 0 && !hidden {
                    let t = (s.vz + (s.vz * s.vz + 3.2 * max(s.bz, 0)).squareRoot()) / 1.6
                    let spot = pt(s.lx, s.ly)
                    c.fill(dot(spot, CGFloat(max(6, 15 - t * 7))), with: .color(night.opacity(0.55)))
                    c.stroke(dot(spot, 16), with: .color(lime), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                for i in 0...1 {
                    let p = pt(s.p[i][0], s.p[i][1])
                    let reach = CGRect(x: p.x - w * (g.rk(i) == 8 ? 0.18 : 0.11), y: p.y - 7, width: w * (g.rk(i) == 8 ? 0.36 : 0.22), height: 14)
                    c.fill(Path(roundedRect: reach, cornerRadius: 7), with: .color(cream.opacity(0.35)))
                    drawRacket(c, g.rk(i), CGPoint(x: p.x + 24, y: p.y - 6))
                    c.fill(dot(p, 19), with: .color(i == me ? sun : teal))
                    c.stroke(dot(p, 19), with: .color(night), lineWidth: 3)
                    c.draw(Text(hats[s.hat[i]].0.prefix(2).trimmingCharacters(in: .whitespaces)).font(.system(size: 24)), at: CGPoint(x: p.x, y: p.y - 18))
                }
                // your tilt aim
                var arrow = Path()
                arrow.move(to: pt(s.p[me][0], s.p[me][1]))
                arrow.addLine(to: pt(s.p[me][0] + s.aim[me] * 0.15, s.p[me][1] + (me == 0 ? -0.09 : 0.09)))
                c.stroke(arrow, with: .color(sun), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 6]))
                let k = g.rk(me)
                if k == 9 {   // Scope: exact landing spot of your shot
                    var lx = 0.5 + s.aim[me] * 0.36, ly = me == 0 ? 0.21 : 0.79
                    var good = lx >= 0.2 && lx <= 0.8
                    if !s.live && s.server == me {
                        let cx = g.rightSide(me) ? 0.35 : 0.65
                        lx = cx + s.aim[me] * 0.17
                        ly = me == 0 ? 0.35 : 0.65
                        good = abs(lx - cx) <= 0.15
                    }
                    c.stroke(dot(pt(lx, ly), 13), with: .color(good ? rgb(0x6FE08A) : rgb(0xFF3B30)), lineWidth: 3)
                    line(lx - 0.04, ly, lx + 0.04, ly, 2)
                }
                if k == 7 && s.live && s.hitter == me {   // Psychic: their next shot
                    let ox = 0.5 + s.aim[1 - me] * 0.36, oy = me == 0 ? 0.79 : 0.21
                    c.stroke(dot(pt(ox, oy), 15), with: .color(rgb(0xC48BFF)), style: StrokeStyle(lineWidth: 3, dash: [3, 4]))
                }
                let ground = pt(s.bx, s.by)
                if hidden { return }
                c.fill(dot(ground, 6), with: .color(night.opacity(0.4)))
                let z = CGFloat(max(s.bz, 0))
                c.fill(dot(CGPoint(x: ground.x, y: ground.y - z * 60), 8 + z * 9), with: .color(s.live && s.power ? rgb(0xFF3B30) : rgb(balls[ballSkin].color)))
            }
            .overlay { if !s.started { rollCard } }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let start = dragStart ?? g.s.p[me]
                    dragStart = start
                    let gain = g.rk(me) == 5 ? 2.1 : 1.4
                    let sign: Double = flip ? -1 : 1
                    g.move(x: start[0] + sign * Double(v.translation.width / w) * gain,
                           y: start[1] + sign * Double(v.translation.height / h) * gain)
                }
                .onEnded { _ in
                    dragStart = nil
                })
        }
    }
}
