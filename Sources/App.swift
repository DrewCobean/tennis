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
    var meter = [0.0, 0.0]
    var over = false, streak = 0
    var focus = 0, owner = 0, rt = 0, best = 0
    var ox = 0.5
    var close = false
    var perf = [0, 0], outs = [0, 0], aces = [0, 0]
    var mx = 0.5, my = 0.5
    var isSuper = false
    var pop = "", popSide = 0, popTk = 0, tk = 0, shake = 0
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
    var goal = [0.5, 0.88]
    private var zero = 0.0
    // treat however you're holding the phone right now as straight
    func recenter() { zero = max(-0.25, min(0.25, motion.deviceMotion?.gravity.x ?? 0)) }
    private var freeze = 0
    var trail: [[Double]] = []
    private var cpuSpeed = 0.008

    func rk(_ i: Int) -> Int { s.normal ? -1 : s.racket[i] }

    private func fresh() -> GameState {
        var n = GameState()
        goal = side == 0 ? [0.5, 0.88] : [0.5, 0.12]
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
        recenter()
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
        let dx = min(max(x, 0), 1) - s.p[1][0], dy = min(max(y, 0.03), 0.2) - s.p[1][1]
        let d = (dx * dx + dy * dy).squareRoot()
        let k = d > cpuSpeed ? cpuSpeed / d : 1
        s.p[1] = [s.p[1][0] + dx * k, s.p[1][1] + dy * k]
        if s.started && !s.live && s.server == 1 && !s.over && (!s.toss || s.vz < Double.random(in: -0.1...0.2)) { act(1, 1) }
        if s.live && s.hitter == 0 && s.meter[1] >= 1 { act(1, 1) }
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
    // where your finger wants you; you run there at a limited speed
    func move(x: Double, y: Double) {
        let cx = min(max(x, 0), 1)
        let cy = side == 0 ? min(max(y, 0.8), 0.97) : min(max(y, 0.03), 0.2)
        goal = [cx, cy]
    }

    private func advance(_ dt: Double) {
        if !s.live && !s.over && s.server == side {   // serving: slide along your half of the baseline
            goal = [rightSide(side) ? min(max(goal[0], 0.52), 0.9) : min(max(goal[0], 0.1), 0.48), side == 0 ? 0.94 : 0.06]
        }
        let sp = (rk(side) == 5 ? 1.5 : 1.0) * 1.8 * dt
        let dx = goal[0] - s.p[side][0], dy = goal[1] - s.p[side][1]
        let d = (dx * dx + dy * dy).squareRoot()
        let k = d > sp ? sp / d : 1
        s.p[side] = [s.p[side][0] + dx * k, s.p[side][1] + dy * k]
    }

    // serve, or start a rematch
    func tap() {
        command(1) }
    func roll() { command(2) }
    func ready() { recenter(); command(3) }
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
            if s.meter[i] >= 1 && s.focus == 0 { s.focus = 240; s.owner = i; s.meter[i] = 0; popup("FOCUS!", i) }
        } else if s.started && !s.live && !s.over && s.server == i && pause == 0 {
            if !s.toss {
                s.toss = true
                s.note = 0
                s.bz = 0.12
                s.vz = 0.9
            } else { serve(i) }
        }
    }

    private func launch(_ tx: Double, _ ty: Double, _ t: Double) {
        target = (tx, ty)
        s.lx = tx
        s.ly = ty
        s.ox = s.bx
        if s.zz { s.zig = t / 2 }   // Lightning: the curve flips halfway
        s.vx = (tx - s.bx) / t - (s.zz ? s.ax * t / 4 : 0.5 * s.ax * t)
        s.vy = (ty - s.by) / t
        s.vz = (0.8 * t * t - s.bz) / t
    }

    // tap at the top of the toss for a fast, accurate serve
    private func serve(_ i: Int) {
        let off = abs(s.vz)
        let miss = off < 0.2 ? 0.015 : (off < 0.4 ? 0.04 : 0.11)
        var tx = (rightSide(i) ? 0.3 : 0.7) + s.aim[i] * 0.2 + Double.random(in: -miss...miss)
        var depth = 0.15 + Double.random(in: -miss...miss)
        if rk(i) == 6 {   // Safety racket: always in the box
            let c = rightSide(i) ? 0.3 : 0.7
            tx = min(max(tx, c - 0.15), c + 0.15)
            depth = min(max(depth, 0.1), 0.2)
        }
        s.power = off < 0.2 || rk(i) == 1
        s.streak = s.power ? 1 : 0
        if off < 0.2 { s.meter[i] = min(1, s.meter[i] + 0.34); popup("PERFECT SERVE", i) }
        s.toss = false
        s.serving = true
        start(i)
        s.ax = rk(i) == 2 ? (tx > 0.5 ? -1.1 : 1.1) : 0                       // Curved
        if rk(i) == 4 { s.zz = true; s.ax = Bool.random() ? 1.8 : -1.8 }      // Lightning
        launch(tx, i == 0 ? 0.5 - depth : 0.5 + depth, s.power ? 0.8 : 1.05)
    }

    private func popup(_ t: String, _ i: Int) {
        s.pop = t
        s.popSide = i
        s.popTk = tick
    }

    private func start(_ i: Int) {
        s.hitter = i
        s.bounces = 0
        s.live = true
        s.zz = false
        s.isSuper = false
        s.rally += 1
        s.best = max(s.best, s.rally)
        tapped = [false, false]
        contact = tick
        cpuOffset = Double.random(in: -0.1...0.1)
        if solo { s.aim[1] = Double.random(in: -0.85...0.85) }
    }

    private func step() {
        tick += 1
        if s.live || s.over { trail.append([s.bx, s.by, s.bz]); if trail.count > 12 { trail.removeFirst() } } else { trail.removeAll() }
        let dt = 1.0 / 60.0
        let g = (motion.deviceMotion?.gravity.x ?? 0) - zero
        s.aim[side] = min(max(g / 0.25, -1), 1) * (side == 0 ? 1 : -1)
        advance(dt)
        if let t = remote {
            let o = 1 - side
            s.p[o] = [s.p[o][0] + (t[0] - s.p[o][0]) * 0.4, s.p[o][1] + (t[1] - s.p[o][1]) * 0.4]
        }
        if !isHost {
            if s.live || s.over { predict(s.over ? dt * 0.35 : dt) }
            if s.toss { s.vz -= 1.6 * dt; s.bz += s.vz * dt }
            if tick % 2 == 0 { send(Msg(pos: [s.p[1][0], s.p[1][1], s.aim[1]]), .unreliable) }
            return
        }
        s.tk = tick
        if s.shake > 0 { s.shake -= 1 }
        if s.focus > 0 { s.focus -= 1 }
        s.rt = pause
        guard s.winner < 0 else { broadcast(); return }
        if freeze > 0 { freeze -= 1; broadcast(); return }   // hit-stop
        if solo { cpu() }
        if pause > 0 { pause -= 1 }
        for i in 0...1 {
            still[i] = abs(s.p[i][0] - last[i][0]) + abs(s.p[i][1] - last[i][1]) < 0.006 ? still[i] + 1 : 0
            last[i] = s.p[i]
        }
        if s.over {
            predictMove(dt * 0.35)   // let the ball finish its flight in slow motion
            if s.bz < 0 { s.bz = 0; s.vz = abs(s.vz) * 0.5 }
            if pause == 0 { s.over = false }
        } else if !s.live {
            let i = s.server
            let x = s.p[i][0]
            s.p[i] = [rightSide(i) ? min(max(x, 0.52), 0.9) : min(max(x, 0.1), 0.48), i == 0 ? 0.94 : 0.06]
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
                if s.bounces == 1 { s.mx = s.bx; s.my = s.by }
                if s.bounces == 1 {
                    let up = s.hitter == 0
                    let inY = up ? (s.by >= 0.08 && s.by < 0.5) : (s.by > 0.5 && s.by <= 0.92)
                    if s.serving {
                        let inBox = rightSide(s.hitter) ? (s.bx >= 0.1 && s.bx <= 0.5) : (s.bx >= 0.5 && s.bx <= 0.9)
                        if !(inBox && inY && abs(s.by - 0.5) <= 0.21) { fault() }
                        else { s.faults = 0 }
                    } else if !(inY && s.bx >= 0.1 && s.bx <= 0.9) { point(to: 1 - s.hitter, note: 3) }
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
        var dt = slow ? dt0 * 0.6 : dt0
        if s.focus > 0 && s.hitter != s.owner { dt *= 0.45 }   // Focus slows the incoming ball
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
        let reach = rk(i) == 8 ? 0.18 : 0.11
        let u = reach / 0.11
        let dx = abs(s.bx - s.p[i][0])
        let lunge = dx >= reach && dx < reach + 0.08            // diving save
        guard past > -0.012 && past < 0.05 && (dx < reach || lunge) else { return }
        // positioning is the skill: be there early and dead centre
        let perfect = dx < 0.03 && still[i] >= 12 && !lunge
        let weak = dx >= 0.07 * u || lunge
        let power = (perfect || rk(i) == 1) && !lunge
        let focused = s.focus > 0 && s.owner == i && !weak
        let gain = perfect ? 0.34 : (weak ? 0 : 0.1)
        s.meter[i] = min(1, s.meter[i] + (focused ? 0 : gain))
        var text = weak ? "STRETCH" : "GOOD"
        if perfect { text = "PERFECT!" }
        if lunge { text = "DIVE!" }
        if focused { text = "FOCUS!" }
        if perfect { s.perf[i] += 1 }
        popup(text, i)
        s.power = power || focused
        if s.owner == i { s.focus = 0 }
        s.streak = s.power ? s.streak + 1 : 0
        s.serving = false
        start(i)
        s.isSuper = focused
        let k = rk(i)
        let miss = k == 9 ? 0 : (lunge ? 0.12 : (weak ? 0.08 : 0.045))
        var tx = 0.5 + s.aim[i] * 0.45 + Double.random(in: -miss...miss)
        var depth = weak ? Double.random(in: 0.12...0.2) : Double.random(in: 0.22...0.36)
        if k == 6 { tx = min(max(tx, 0.15), 0.85); depth = min(depth, 0.38) }   // Safety
        // rallies get faster and faster, power-shot streaks get vicious
        var t = 1.2 * pow(0.945, Double(s.rally))
        if weak { t *= 1.15 }
        if s.power { t *= max(0.5, 0.78 - 0.05 * Double(s.streak)) }
        t *= 1.06 - 0.14 * min(abs(s.aim[i]), 1)   // wide shots are faster, down the middle is slower
        t = max(t, 0.5)
        s.ax = k == 2 ? (tx > 0.5 ? -1.1 : 1.1) : 0
        if k == 4 { s.zz = true; s.ax = Bool.random() ? 1.8 : -1.8 }
        launch(tx, i == 0 ? 0.5 - depth : 0.5 + depth, t)
        if s.power { freeze = focused ? 6 : 3; s.shake = focused ? 12 : 6 }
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
            pause = 80
            s.over = true
        }
    }

    private func point(to w: Int, note: Int = 0) {
        s.live = false
        s.ax = 0
        s.faults = 0
        s.rally = 0
        s.scorer = w
        s.note = note
        s.over = true
        s.streak = 0
        s.focus = 0
        if note == 3 { s.outs[1 - w] += 1 }
        if s.serving && w == s.hitter { s.aces[w] += 1 }
        let yEdge = s.hitter == 0 ? s.my - 0.08 : 0.92 - s.my
        let margin = min(s.mx - 0.1, 0.9 - s.mx, yEdge)
        s.close = s.bounces > 0 && note != 2 && abs(margin) < 0.035 && (note == 3) == (margin < 0)
        pause = s.close ? 220 : 100
        s.points[w] += 1
        s.meter[1 - w] = min(1, s.meter[1 - w] + 0.2)   // comeback charge
        s.shake = 8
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
    ("Mirage Racket", "Your opponent sees two balls. Only one is real", "🎭"),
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
let hats: [(String, Int)] = [("  No hat", 0), ("🧢 Cap", 0), ("🎀 Bow", 0), ("🎩 Top hat", 0), ("👑 Crown", 0), ("😎 Shades", 0), ("🤠 Cowboy", 0), ("🎧 Headphones", 0)]
let courts: [(name: String, need: Int, color: Int)] = [
    ("Clay", 0, 0xC65D3B), ("Grass", 0, 0x4C8C4A), ("Hard court", 0, 0x2F6DB0), ("Midnight", 0, 0x171A3A), ("Sunset", 0, 0xD1495B), ("Ice", 0, 0x7FB7D9)]
let balls: [(name: String, need: Int, color: Int)] = [
    ("Classic", 0, 0xE4F26A), ("Bubblegum", 0, 0xFF8AC4), ("Snowball", 0, 0xFFFFFF), ("Gold", 0, 0xFFD24A), ("Neon", 0, 0x7DF9FF), ("Ember", 0, 0xFF7A1A)]

struct TapPad: View {
    let label: String
    let action: () -> Void
    @State private var down = false
    var body: some View {
        Text(label.isEmpty ? " " : label).font(serif(24)).foregroundColor(night)
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 18).fill(down ? lime : sun))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; action() } }
                .onEnded { _ in down = false })
            .opacity(label.isEmpty ? 0 : 1)
            .allowsHitTesting(!label.isEmpty)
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
    @AppStorage("unlocked") private var unlocked = ""
    @State private var reward = ""
    @AppStorage("hat") private var hat = 0
    @AppStorage("courtSkin") private var courtSkin = 0
    @AppStorage("ballSkin") private var ballSkin = 0
    @State private var locker = false
    @State private var help = false
    @AppStorage("wild") private var wild = true
    @AppStorage("diff") private var diff = 1
    @AppStorage("bestRally") private var bestRally = 0
    @AppStorage("matches") private var matches = 0
    @AppStorage("perfects") private var perfects = 0

    var body: some View {
        ZStack {
            night.ignoresSafeArea()
            if g.connected { match } else { menu }
        }
        .foregroundColor(cream)
        .preferredColorScheme(.dark)
        .onChange(of: g.s.popTk) { _ in
            let big = g.s.pop.hasPrefix("PERFECT") || g.s.pop == "SUPER!"
            UIImpactFeedbackGenerator(style: big ? .heavy : .light).impactOccurred()
        }
        .onChange(of: g.s.points) { _ in
            UINotificationFeedbackGenerator().notificationOccurred(g.s.scorer == g.side ? .success : .warning)
        }
        .onChange(of: g.connected) { on in if on { g.wear(hat) } }
        .onChange(of: g.s.winner) { w in
            reward = ""
            if w >= 0 { matches += 1; perfects += g.s.perf[g.side] }
            if w == g.side && !g.solo { wins += 1; reward = grant() }   // no drops from the computer
        }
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

    var allItems: [String] {
        (1..<hats.count).map { "h\($0)" } + (1..<courts.count).map { "c\($0)" } + (1..<balls.count).map { "b\($0)" }
    }

    func owned(_ token: String) -> Bool { unlocked.split(separator: ",").contains(Substring(token)) }

    func itemName(_ t: String) -> String {
        let n = Int(t.dropFirst()) ?? 0
        switch t.first {
        case "h": return String(hats[n].0.dropFirst(2))
        case "c": return courts[n].name + " court"
        default: return balls[n].name + " ball"
        }
    }

    // every win drops one random cosmetic you don't own yet
    func grant() -> String {
        guard let t = allItems.filter({ !owned($0) }).randomElement() else { return "" }
        unlocked += (unlocked.isEmpty ? "" : ",") + t
        return itemName(t)
    }

    var lockerView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Locker & stats").font(serif(34))
                Text("Wins: \(wins)   Best rally: \(bestRally)   Unlocked: \(unlocked.split(separator: ",").count)/\(allItems.count)")
                Text("Matches: \(matches)   Perfect hits: \(perfects)").font(.footnote)
                Text("Beat another player to unlock a random item").font(.footnote).foregroundColor(sun)
                shelf("Hats", "h", hats.map { $0.0 }, $hat)
                shelf("Courts", "c", courts.map { $0.name }, $courtSkin)
                shelf("Balls", "b", balls.map { $0.name }, $ballSkin)
                Button("Done") { locker = false }.buttonStyle(Pill(fill: sun))
            }
            .padding(24)
        }
        .background(night.ignoresSafeArea())
        .foregroundColor(cream)
    }

    func shelf(_ title: String, _ kind: String, _ names: [String], _ pick: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(serif(20))
            ForEach(names.indices, id: \.self) { i in
                let open = i == 0 || owned("\(kind)\(i)")
                Button { pick.wrappedValue = i } label: {
                    HStack {
                        Text(open ? names[i] : "🔒 ???")
                        Spacer()
                        Text(pick.wrappedValue == i ? "✓" : "")
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).stroke(pick.wrappedValue == i ? sun : cream.opacity(0.25)))
                }
                .disabled(!open).opacity(open ? 1 : 0.45)
            }
        }
    }

    var helpView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How to play").font(serif(32))
            Text("Drag to move. Tilt your phone to aim. The ball is hit automatically when it reaches you.")
            Text("Shots are hit for you. Position is the skill: get there early and stand dead centre for a PERFECT power shot. Reaching far out gives a weak STRETCH shot. You stay near the baseline, and rallies get faster and faster. Chain power shots for a fire streak.")
            Text("Perfect hits and lost points fill your FOCUS bar. When full, tap FOCUS during a rally to slow their ball. Get into a good spot while it lasts for a power shot.")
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
                Image("backdrop").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 16)
                HStack(spacing: 60) {
                    Image("front_swing").resizable().scaledToFit()
                    Image("back_swing").resizable().scaledToFit().scaleEffect(x: -1, y: 1)
                }
                .frame(height: 100)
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
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 14).fill(cream.opacity(0.08)))
    }

    var padLabel: String {
        let s = g.s
        if s.winner >= 0 { return "PLAY AGAIN" }
        if s.started && !s.live && !s.over && s.server == g.side { return s.toss ? "HIT!" : "TOSS" }
        if s.live && s.meter[g.side] >= 1 && s.focus == 0 { return "FOCUS" }
        return ""
    }

    var banner: String {
        let s = g.s
        if !s.started { return "Pick your racket" }
        if s.winner >= 0 { return s.winner == g.side ? "You win!" + (reward.isEmpty ? "" : " 🎁 " + reward) : "They win" }
        if s.live && s.isSuper { return "FOCUS SHOT!" }
        if s.live && s.streak >= 2 { return "🔥 x\(s.streak) power streak" }
        if s.live { return s.power ? "Power shot!" : (s.rally >= 4 ? "Rally \(s.rally)" : "") }
        if s.note == 1 { return "Fault. Second serve" }
        let calls = ["", "", "Double fault! ", "Out! "]
        let call = s.scorer < 0 ? "" : calls[s.note] + (s.scorer == g.side ? "Your point. " : "Their point. ")
        return call + (s.server == g.side ? (s.toss ? "Tap at the top!" : "Tap to toss") : "")
    }

    func bar(_ i: Int, _ color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(cream.opacity(0.15))
                Capsule().fill(g.s.meter[i] >= 1 ? lime : color)
                    .frame(width: geo.size.width * CGFloat(g.s.meter[i]))
            }
        }
        .frame(height: 7)
    }

    var meters: some View {
        HStack(spacing: 12) {
            bar(g.side, sun)
            Text(g.s.meter[g.side] >= 1 ? "FOCUS READY" : "FOCUS").font(.system(size: 10, weight: .heavy)).tracking(1.5)
                .foregroundColor(g.s.meter[g.side] >= 1 ? lime : cream.opacity(0.6))
            bar(1 - g.side, teal)
        }
    }

    var match: some View {
        VStack(spacing: 8) {
            board("You · " + rackets[g.s.racket[g.side]].name, g.side, sun)
            board((g.solo ? "CPU · " : "Them · ") + rackets[g.s.racket[1 - g.side]].name, 1 - g.side, teal)
            meters
            court
            aimBar
            TapPad(label: padLabel) { g.tap() }
            HStack {
                Text(banner).font(serif(19)).lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                Button("Recenter tilt") { g.recenter() }.font(.footnote.bold()).foregroundColor(lime)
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

    var statsCard: some View {
        let a = g.side, b = 1 - g.side
        let rows: [(String, Int, Int)] = [("Points", g.s.points[a], g.s.points[b]), ("Perfect hits", g.s.perf[a], g.s.perf[b]),
                                          ("Aces", g.s.aces[a], g.s.aces[b]), ("Balls out", g.s.outs[a], g.s.outs[b])]
        return VStack(spacing: 10) {
            Text("Match stats").font(serif(26))
            ForEach(rows.indices, id: \.self) { i in
                HStack {
                    Text("\(rows[i].1)").foregroundColor(sun).frame(width: 40)
                    Text(rows[i].0).frame(width: 130)
                    Text("\(rows[i].2)").foregroundColor(teal).frame(width: 40)
                }
                .font(serif(18))
            }
            Text("Longest rally: \(g.s.best)").font(.footnote)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 20).fill(night.opacity(0.94)))
    }

    var aimBar: some View {
        let aim = g.s.aim[g.side] * (g.side == 0 ? 1 : -1)
        let red = rgb(0xFF3B30), orange = rgb(0xFFA62B), green = rgb(0x6FE08A)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [red, orange, green, green, green, orange, red], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                Circle().fill(cream).frame(width: 18, height: 18).blur(radius: 2)
                    .offset(x: (geo.size.width - 18) * CGFloat((aim + 1) / 2))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
    }

    var court: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let flip = g.side == 1
            let s = g.s, me = g.side
            Canvas { c0, _ in
                var c = c0
                if s.shake > 0 {
                    c.translateBy(x: Double.random(in: -1...1) * Double(s.shake) * 0.7, y: Double.random(in: -1...1) * Double(s.shake) * 0.7)
                }
                // perspective: wide court, far end smaller and higher
                func sc(_ y: Double) -> CGFloat { CGFloat(0.66 + 0.34 * (flip ? 1 - y : y)) }
                func P(_ x: Double, _ y: Double, _ z: Double = 0) -> CGPoint {
                    let v = flip ? 1 - y : y
                    let px = (flip ? 1 - x : x) - 0.5
                    return CGPoint(x: w / 2 + CGFloat(px) * w * 0.98 * sc(y),
                                   y: h * CGFloat(0.16 + 0.8 * pow(v, 1.25)) - CGFloat(z) * 80 * sc(y))
                }
                func oval(_ p: CGPoint, _ rx: CGFloat, _ ry: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: p.x - rx, y: p.y - ry, width: rx * 2, height: ry * 2))
                }
                func poly(_ q: [CGPoint]) -> Path {
                    var p = Path()
                    p.move(to: q[0])
                    for x in q.dropFirst() { p.addLine(to: x) }
                    p.closeSubpath()
                    return p
                }
                func seg(_ a: CGPoint, _ b: CGPoint, _ col: Color, _ wd: CGFloat) {
                    var p = Path()
                    p.move(to: a)
                    p.addLine(to: b)
                    c.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: wd, lineCap: .round))
                }
                func ln(_ a: (Double, Double), _ b: (Double, Double), _ wd: CGFloat) { seg(P(a.0, a.1), P(b.0, b.1), cream, wd) }

                // painted stadium at sunset
                c.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(night))
                c.draw(Image("backdrop"), in: CGRect(x: 0, y: 0, width: w, height: h * 0.2))
                // court: darker surround, mown stripes, lines
                let tone = rgb(courts[courtSkin].color)
                c.fill(poly([P(-0.1, 0.0), P(1.1, 0.0), P(1.1, 1.0), P(-0.1, 1.0)]), with: .color(tone))
                c.fill(poly([P(-0.1, 0.0), P(1.1, 0.0), P(1.1, 1.0), P(-0.1, 1.0)]), with: .color(Color.black.opacity(0.3)))
                c.fill(poly([P(0.02, 0.08), P(0.98, 0.08), P(0.98, 0.92), P(0.02, 0.92)]), with: .color(tone))
                for n in stride(from: 0, to: 8, by: 2) {
                    let y0 = 0.08 + 0.84 * Double(n) / 8, y1 = 0.08 + 0.84 * Double(n + 1) / 8
                    c.fill(poly([P(0.02, y0), P(0.98, y0), P(0.98, y1), P(0.02, y1)]), with: .color(Color.white.opacity(0.06)))
                }
                c.fill(poly([P(0.02, 0.08), P(0.98, 0.08), P(0.98, 0.92), P(0.02, 0.92)]), with: .linearGradient(
                    Gradient(colors: [Color.black.opacity(0.22), Color.white.opacity(0.1), Color.black.opacity(0.12)]),
                    startPoint: CGPoint(x: 0, y: h * 0.2), endPoint: CGPoint(x: 0, y: h)))
                ln((0.02, 0.08), (0.98, 0.08), 3); ln((0.02, 0.92), (0.98, 0.92), 3)
                ln((0.02, 0.08), (0.02, 0.92), 2); ln((0.98, 0.08), (0.98, 0.92), 2)
                ln((0.1, 0.08), (0.1, 0.92), 3); ln((0.9, 0.08), (0.9, 0.92), 3)
                ln((0.1, 0.29), (0.9, 0.29), 2); ln((0.1, 0.71), (0.9, 0.71), 2)
                ln((0.5, 0.29), (0.5, 0.71), 2)
                if s.started && !s.live && !s.over && s.winner < 0 {   // light up the box being served into
                    let cx = g.rightSide(s.server) ? 0.3 : 0.7
                    let y0 = s.server == 0 ? 0.29 : 0.5
                    let box = poly([P(cx - 0.2, y0), P(cx + 0.2, y0), P(cx + 0.2, y0 + 0.21), P(cx - 0.2, y0 + 0.21)])
                    c.fill(box, with: .color(lime.opacity(0.3)))
                    c.stroke(box, with: .color(lime), lineWidth: 3)
                }

                func figure(_ i: Int) {
                    let p = P(s.p[i][0], s.p[i][1]), k = sc(s.p[i][1]) * 1.3
                    let rx = CGFloat(g.rk(i) == 8 ? 0.18 : 0.11) * w * sc(s.p[i][1])
                    c.fill(oval(p, rx, 5 * k), with: .color(cream.opacity(0.14)))
                    c.fill(oval(p, 17 * k, 5 * k), with: .color(Color.black.opacity(0.4)))
                    let swinging = s.popSide == i && s.tk - s.popTk < 14
                    let swing = swinging ? Double(s.tk - s.popTk) / 14 : -1
                    let moved = i == me && abs(g.goal[0] - s.p[i][0]) < 0.004 ? false : (i == me || s.live)
                    let phase = Int(s.p[i][0] * 40) % 2
                    let pose = swinging ? "swing" : (moved ? (phase == 0 ? "runa" : "runb") : "idle")
                    let lift: CGFloat = moved && phase == 0 ? 2 : 0
                    func at(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: p.x + dx * k, y: p.y + (dy - lift) * k) }
                    c.draw(Image((i == me ? "back_" : "front_") + pose),
                           in: CGRect(x: p.x - 36 * k, y: p.y - (81 + lift) * k, width: 72 * k, height: 86 * k))
                    if s.hat[i] > 0, let e = hats[s.hat[i]].0.first {
                        c.draw(Text(String(e)).font(.system(size: 22 * k)), at: at(0, -74))
                    }
                    var rc = c
                    rc.translateBy(x: p.x + 22 * k, y: p.y - (32 + lift) * k)
                    if swing >= 0 { rc.rotate(by: .degrees(80 - swing * 200)) }
                    rc.translateBy(x: 6 * k, y: -6 * k)
                    rc.scaleBy(x: k, y: k)
                    drawRacket(rc, g.rk(i), .zero)
                }
                figure(1 - me)
                // net with mesh and posts
                let nl = P(-0.02, 0.5), nr = P(1.02, 0.5), nlt = P(-0.02, 0.5, 0.11), nrt = P(1.02, 0.5, 0.11)
                c.fill(poly([nl, nr, nrt, nlt]), with: .color(night.opacity(0.4)))
                for n in 0...26 {
                    let x = -0.02 + 1.04 * Double(n) / 26
                    seg(P(x, 0.5), P(x, 0.5, 0.11), night.opacity(0.55), 1)
                }
                for z in [0.04, 0.08] { seg(P(-0.02, 0.5, z), P(1.02, 0.5, z), night.opacity(0.5), 1) }
                seg(nlt, nrt, cream, 4)
                seg(P(-0.02, 0.5), P(-0.02, 0.5, 0.14), night, 4)
                seg(P(1.02, 0.5), P(1.02, 0.5, 0.14), night, 4)
                figure(me)

                // your aim: green is safe, orange is close to the line, red is out
                let mine = s.started && s.winner < 0 && !s.over && ((s.live && s.hitter != me) || (!s.live && s.server == me))
                if mine {
                    var lx = 0.5 + s.aim[me] * 0.45, ly = me == 0 ? 0.21 : 0.79
                    var edge = 0.4 - abs(lx - 0.5)
                    if !s.live {
                        let cx = g.rightSide(me) ? 0.3 : 0.7
                        lx = cx + s.aim[me] * 0.2
                        ly = me == 0 ? 0.35 : 0.65
                        edge = 0.2 - abs(lx - cx)
                    }
                    let col = Color(hue: 0.33 * min(max((edge + 0.03) / 0.2, 0), 1), saturation: 0.85, brightness: 1)
                    let a = P(s.p[me][0], s.p[me][1], 0.15), b = P(lx, ly)
                    var aim = Path()
                    aim.move(to: a)
                    aim.addLine(to: CGPoint(x: a.x + (b.x - a.x) * 0.5, y: a.y + (b.y - a.y) * 0.5))
                    c.stroke(aim, with: .color(col), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [2, 7]))
                    if g.rk(me) == 9 { c.stroke(oval(b, 16 * sc(ly), 8 * sc(ly)), with: .color(col), lineWidth: 3) }   // Scope
                }
                // first-bounce shadow
                let hidden = s.live && g.rk(s.hitter) == 3 && s.hitter != me && s.by > 0.3 && s.by < 0.7
                if s.live && s.bounces == 0 && !hidden {
                    let t = (s.vz + (s.vz * s.vz + 3.2 * max(s.bz, 0)).squareRoot()) / 1.6
                    let spot = P(s.lx, s.ly), k = sc(s.ly)
                    let r = CGFloat(max(6, 16 - t * 8)) * k
                    c.fill(oval(spot, r * 1.6, r * 0.8), with: .color(night.opacity(0.55)))
                    c.stroke(oval(spot, r * 2.2, r * 1.1), with: .color(lime), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                if s.over {   // where it landed, and the call
                    c.stroke(oval(P(s.mx, s.my), 14 * sc(s.my), 7 * sc(s.my)), with: .color(rgb(0xFF3B30)), lineWidth: 3)
                    let call = ["", "FAULT", "DOUBLE FAULT", "OUT!"][s.note]
                    if !call.isEmpty { c.draw(Text(call).font(serif(44)).foregroundColor(rgb(0xFF3B30)), at: CGPoint(x: w / 2, y: h * 0.42)) }
                }
                let age = s.tk - s.popTk
                if !s.pop.isEmpty && age >= 0 && age < 50 {
                    let q = P(s.p[s.popSide][0], s.p[s.popSide][1]), k = sc(s.p[s.popSide][1])
                    let hot = s.pop.hasPrefix("PERFECT") || s.pop == "SUPER!"
                    if age < 18 {   // hit burst
                        c.stroke(oval(CGPoint(x: q.x, y: q.y - 30 * k), CGFloat(12 + age * 2) * k, CGFloat(12 + age * 2) * k), with: .color((hot ? sun : cream).opacity(1 - Double(age) / 18)), lineWidth: 3)
                    }
                    c.draw(Text(s.pop).font(serif(22)).foregroundColor(hot ? sun : cream), at: CGPoint(x: q.x, y: q.y - 84 * k - CGFloat(age) * 0.7))
                }
                if hidden { return }
                let mirage = s.live && s.bounces == 0 && g.rk(s.hitter) == 7 && s.hitter != me
                for (n, q) in (mirage ? [] : g.trail).enumerated() {
                    let a = Double(n) / 12
                    let col = s.isSuper ? rgb(0xFF7A1A) : (s.power ? rgb(0xFF3B30) : rgb(balls[ballSkin].color))
                    let rr = CGFloat(2 + a * 5) * sc(q[1])
                    c.fill(oval(P(q[0], q[1], q[2]), rr, rr), with: .color(col.opacity(a * 0.5)))
                }
                let k = sc(s.by), gp = P(s.bx, s.by), bp = P(s.bx, s.by, max(s.bz, 0))
                c.fill(oval(gp, 9 * k, 4 * k), with: .color(Color.black.opacity(0.4)))
                let col = s.live && s.isSuper ? rgb(0xFF7A1A) : (s.live && s.power ? rgb(0xFF3B30) : rgb(balls[ballSkin].color))
                if s.live && s.power { c.fill(oval(bp, 16 * k, 16 * k), with: .color(col.opacity(0.3))) }
                c.fill(oval(bp, 9 * k, 9 * k), with: .color(col))
                c.fill(oval(CGPoint(x: bp.x - 2.5 * k, y: bp.y - 3 * k), 2.5 * k, 2.5 * k), with: .color(Color.white.opacity(0.7)))
                if mirage {   // the fake ball and its fake shadow
                    let fx = 2 * s.ox - s.bx
                    c.fill(oval(P(fx, s.by), 9 * k, 4 * k), with: .color(Color.black.opacity(0.4)))
                    let fb = P(fx, s.by, max(s.bz, 0))
                    c.fill(oval(fb, 9 * k, 9 * k), with: .color(col))
                    c.fill(oval(CGPoint(x: fb.x - 2.5 * k, y: fb.y - 3 * k), 2.5 * k, 2.5 * k), with: .color(Color.white.opacity(0.7)))
                    c.stroke(oval(P(2 * s.ox - s.lx, s.ly), 22 * sc(s.ly), 11 * sc(s.ly)), with: .color(lime), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                if s.toss {   // serve timing: the ring goes green at the top of the toss
                    let now = abs(s.vz) < 0.2
                    c.stroke(oval(bp, 20 * k, 20 * k), with: .color(now ? lime : cream.opacity(0.5)), lineWidth: now ? 5 : 2)
                    if now { c.draw(Text("NOW!").font(serif(26)).foregroundColor(lime), at: CGPoint(x: bp.x, y: bp.y - 36 * k)) }
                }
                if s.over && s.close && 220 - s.rt > 30 {   // close call replay, zoomed on the line
                    let mid = CGPoint(x: w / 2, y: h * 0.63), zoom: CGFloat = 1300
                    let card = Path(roundedRect: CGRect(x: mid.x - 110, y: mid.y - 90, width: 220, height: 180), cornerRadius: 16)
                    var z = c
                    z.clip(to: card)
                    z.fill(card, with: .color(tone))
                    func Z(_ x: Double, _ y: Double) -> CGPoint {
                        let dir: Double = flip ? -1 : 1
                        return CGPoint(x: mid.x + CGFloat((x - s.mx) * dir) * zoom, y: mid.y + CGFloat((y - s.my) * dir) * zoom)
                    }
                    for (a, b) in [(Z(0.1, 0), Z(0.1, 1)), (Z(0.9, 0), Z(0.9, 1)), (Z(0, 0.08), Z(1, 0.08)), (Z(0, 0.92), Z(1, 0.92))] {
                        var line = Path()
                        line.move(to: a)
                        line.addLine(to: b)
                        z.stroke(line, with: .color(cream), lineWidth: 10)
                    }
                    let prog = min(1, CGFloat(190 - s.rt) / 90)
                    let out = s.note == 3
                    if prog >= 1 { z.fill(oval(mid, 17, 14), with: .color(night.opacity(0.7))) }
                    z.fill(oval(CGPoint(x: mid.x - (1 - prog) * 70, y: mid.y - (1 - prog) * 80), 15, 15), with: .color(lime.opacity(prog >= 1 ? 0.35 : 1)))
                    c.stroke(card, with: .color(cream), lineWidth: 3)
                    c.draw(Text(prog >= 1 ? (out ? "OUT" : "IN") : "REPLAY").font(serif(30)).foregroundColor(prog >= 1 && out ? rgb(0xFF3B30) : cream), at: CGPoint(x: mid.x, y: mid.y - 62))
                }
            }
            .contentShape(Rectangle())
            .overlay { if !s.started { rollCard } }
            .overlay { if s.winner >= 0 { statsCard } }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let start = dragStart ?? g.goal
                    dragStart = start
                    let sign: Double = flip ? -1 : 1
                    g.move(x: start[0] + sign * Double(v.translation.width / w) * 1.2,
                           y: start[1] + sign * Double(v.translation.height / h) * 0.5)
                }
                .onEnded { _ in dragStart = nil })
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
