import Foundation

/// A browser remote for any phone (Android too): the camera iPhone serves a small page on the local
/// network with the live picture and the buttons. Everything needs the code shown on the game screen.
public struct HTTPRequest: Equatable {
    public let method: String
    public let path: String
    public let query: [String: String]

    /// Parses the request line ("GET /status?k=1234 HTTP/1.1"); nil until the headers are complete.
    public static func parse(_ data: Data) -> HTTPRequest? {
        guard let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") || text.contains("\n\n"),
              let line = text.split(whereSeparator: \.isNewline).first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let target = String(parts[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return HTTPRequest(method: String(parts[0]).uppercased(), path: comps?.path ?? target, query: query)
    }
}

public struct HTTPResponse: Equatable {
    public var status: Int
    public var contentType: String
    public var body: Data

    public init(status: Int, contentType: String = "text/plain; charset=utf-8", body: Data = Data()) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }

    public func serialized() -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 429: reason = "Too Many Requests"
        default: reason = "Error"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// What the page shows (sent as JSON).
public struct WebRemoteStatus: Codable, Equatable {
    public var status: RemoteStatus
    /// Court corners and hoop, normalized, drawn over the picture.
    public var court: [[Double]]?
    public var hoop: [Double]?

    public init(status: RemoteStatus, court: [[Double]]? = nil, hoop: [Double]? = nil) {
        self.status = status
        self.court = court
        self.hoop = hoop
    }
}

/// Anything the local HTTP server can serve.
public protocol HTTPHandling: AnyObject {
    func handle(_ r: HTTPRequest) -> HTTPResponse
    /// A live picture (`/stream.mjpg`): the server keeps the connection open and pushes each new
    /// JPEG from the returned source. Nil = not a stream request (or the code is wrong).
    func stream(_ r: HTTPRequest) -> (() -> Data?)?
}

public extension HTTPHandling {
    func stream(_ r: HTTPRequest) -> (() -> Data?)? { nil }
}

/// The 4-digit code check shared by the remote and the marking page: 10 wrong tries lock it for a
/// minute. Also remembers when the picture was last asked for (frames are encoded only then).
public final class CodeGate {
    public let code: String
    private let lock = NSLock()
    private var failures = 0
    private var lockedUntil: TimeInterval = 0
    private var lastWatch: TimeInterval = -.infinity
    private let clock: () -> TimeInterval

    public enum Outcome: Equatable { case ok, locked, wrong }

    public init(code: String, clock: @escaping () -> TimeInterval) {
        self.code = code
        self.clock = clock
    }

    public func check(_ r: HTTPRequest) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        let now = clock()
        if now < lockedUntil { return .locked }
        guard r.query["k"] == code else {
            failures += 1
            if failures >= 10 { failures = 0; lockedUntil = now + 60 }
            return .wrong
        }
        failures = 0
        if r.path == "/frame.jpg" || r.path == "/stream.mjpg" { lastWatch = now }
        return .ok
    }

    public func watched() {
        lock.lock(); lastWatch = clock(); lock.unlock()
    }

    public var isWatched: Bool {
        lock.lock(); defer { lock.unlock() }
        return clock() - lastWatch < 3
    }

    /// The source for `/stream.mjpg` once the code is right; every pull counts as watching.
    public func stream(_ r: HTTPRequest, frame: @escaping () -> Data?) -> (() -> Data?)? {
        guard r.method == "GET", r.path == "/stream.mjpg", check(r) == .ok else { return nil }
        return { [weak self] in
            self?.watched()
            return frame()
        }
    }
}

/// Routes and access control; the network listener only moves bytes.
public final class WebRemoteLogic: HTTPHandling {
    public let code: String
    public var status: () -> WebRemoteStatus?
    public var command: (RemoteMessage) -> Void
    /// The latest picture as JPEG (nil = none yet).
    public var frame: () -> Data?
    private let gate: CodeGate

    public init(code: String, status: @escaping () -> WebRemoteStatus? = { nil }, command: @escaping (RemoteMessage) -> Void = { _ in },
                frame: @escaping () -> Data? = { nil },
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.code = code
        self.status = status
        self.command = command
        self.frame = frame
        gate = CodeGate(code: code, clock: clock)
    }

    /// Someone watched the picture in the last few seconds: only then are frames encoded.
    public var isWatched: Bool { gate.isWatched }

    public func stream(_ r: HTTPRequest) -> (() -> Data?)? {
        gate.stream(r) { [weak self] in self?.frame() }
    }

    public func handle(_ r: HTTPRequest) -> HTTPResponse {
        if r.path == "/" && r.query["k"] == nil { return html(Self.loginPage) }
        switch gate.check(r) {
        case .locked: return Self.lockedResponse
        case .wrong:
            return r.path == "/" ? html(Self.loginPage.replacingOccurrences(of: "<!--error-->", with: "<p class=err>קוד שגוי</p>"))
                : HTTPResponse(status: 403)
        case .ok: break
        }

        switch (r.method, r.path) {
        case ("GET", "/"):
            return html(Self.page.replacingOccurrences(of: "__CODE__", with: code))
        case ("GET", "/status"):
            guard let s = status(), let data = try? JSONEncoder().encode(s) else { return HTTPResponse(status: 404) }
            return HTTPResponse(status: 200, contentType: "application/json", body: data)
        case ("GET", "/frame.jpg"):
            guard let jpeg = frame() else { return HTTPResponse(status: 404) }
            return HTTPResponse(status: 200, contentType: "image/jpeg", body: jpeg)
        case ("POST", "/cmd"), ("GET", "/cmd"):
            switch r.query["c"] {
            case "mark": command(.mark)
            case "pause": command(.pause)
            case "resume": command(.resume)
            case "finish": command(.finish)
            case "swap": command(.swap)
            default: return HTTPResponse(status: 404)
            }
            return HTTPResponse(status: 204)
        default:
            return HTTPResponse(status: 404)
        }
    }

    private func html(_ s: String) -> HTTPResponse {
        HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(s.utf8))
    }

    static let lockedResponse = HTTPResponse(status: 429, body: Data("נסו שוב בעוד דקה".utf8))

    /// Page script: show the live stream in `img`; if the browser can't, poll single frames.
    /// `live(img, onFrame)` starts it, `live.stop()` / `live.start()` pause and resume.
    static let liveScript = """
    function Live(img,q,every,onFrame){let mode='stream',url=null,busy=false,on=false,timer=null;
      function poll(){if(!on||busy||document.hidden)return;busy=true;fetch(q('/frame.jpg?t='+Date.now())).then(r=>r.ok?r.blob():null).then(b=>{
        if(b&&on&&mode=='poll'){const u=URL.createObjectURL(b);img.src=u;if(url)URL.revokeObjectURL(url);url=u}}).finally(()=>{busy=false})}
      img.addEventListener('load',()=>{if(onFrame)onFrame()});
      img.addEventListener('error',()=>{if(on&&mode=='stream'){mode='poll';timer=setInterval(poll,every)}});
      this.start=()=>{if(on)return;on=true;if(mode=='stream')img.src=q('/stream.mjpg?t='+Date.now());else if(!timer)timer=setInterval(poll,every)};
      this.stop=()=>{on=false;if(timer){clearInterval(timer);timer=null}if(mode=='stream')img.removeAttribute('src')};
      document.addEventListener('visibilitychange',()=>{if(document.hidden){if(on){this.stop();on='was'}}else if(on==='was'){on=false;this.start()}});
      this.start()}
    """

    static let style = """
    <meta name=viewport content="width=device-width,initial-scale=1,viewport-fit=cover">
    <style>
    *{box-sizing:border-box}html,body{margin:0;background:#0b0f19;color:#fff;font-family:-apple-system,system-ui,Roboto,Arial,sans-serif}
    body{direction:rtl;text-align:right;padding:max(12px,env(safe-area-inset-top)) 12px 16px;unicode-bidi:plaintext}
    h1{font-size:20px;margin:4px 0 10px}.err{color:#ff6b6b}
    input{font-size:32px;width:100%;text-align:center;letter-spacing:8px;padding:12px;border-radius:12px;border:0;direction:ltr}
    button{font:inherit;font-weight:700;border:0;border-radius:14px;padding:14px;width:100%;margin-top:10px;color:#fff;cursor:pointer}
    .go{background:#f47321;font-size:22px}.big{background:#f47321;font-size:28px;padding:26px}.sec{background:#2a3142}.stop{background:#8b1e1e}
    .view{position:relative;width:100%;aspect-ratio:16/9;background:#000;border-radius:12px;overflow:hidden}
    .view img,.view svg{position:absolute;inset:0;width:100%;height:100%}.view img{object-fit:contain}
    .row{display:flex;gap:10px;justify-content:space-between;align-items:baseline;margin:10px 0;flex-wrap:wrap}
    .n{font-size:40px;font-weight:800;font-variant-numeric:tabular-nums}.t{font-size:28px;font-variant-numeric:tabular-nums;direction:ltr}
    .muted{color:#9aa3b2;font-size:14px}.pill{background:#2a3142;border-radius:999px;padding:4px 10px;font-size:14px}
    .hot{background:#8b1e1e}.paused{background:#7a5d00}
    </style>
    """

    static let loginPage = """
    <!doctype html><html lang=he dir=rtl><head><meta charset=utf-8><title>שלט רחוק</title>\(style)</head><body>
    <h1>שלט רחוק · רגעים</h1><p class=muted>הקלידו את הקוד שמופיע על מסך המצלמה.</p><!--error-->
    <form method=get action="/"><input name=k inputmode=numeric autocomplete=off maxlength=4 autofocus>
    <button class=go type=submit>התחבר</button></form></body></html>
    """

    static let page = """
    <!doctype html><html lang=he dir=rtl><head><meta charset=utf-8><title>שלט רחוק</title>\(style)</head><body>
    <div class=view><img id=img alt="התמונה מהמצלמה"><svg id=ov viewBox="0 0 1 1" preserveAspectRatio="none"></svg></div>
    <div class=row><div><div class=n id=photos>–</div><div class=muted>רגעים</div></div>
    <div><div class=t id=time>0:00:00</div><div class=muted>זמן</div></div></div>
    <div class=row id=pills></div>
    <button class=big id=mark onclick="cmd('mark')">⭐ סמן רגע!</button>
    <button class=sec id=pause onclick="cmd(paused?'resume':'pause')">⏸ הפסקה (פסק זמן)</button>
    <button class=sec onclick="if(confirm('הקבוצות החליפו צד (מחצית)?'))cmd('swap')">🔄 החלפת צד (מחצית)</button>
    <button class=stop onclick="if(confirm('לסיים את הצילום ולבחור את הרגעים?'))cmd('finish')">⏹ סיים משחק</button>
    <p class=muted id=msg></p>
    <script>
    const K='__CODE__';let paused=false,url=null,busy=false;
    const q=(p)=>p+(p.includes('?')?'&':'?')+'k='+K;
    function cmd(c){fetch(q('/cmd?c='+c),{method:'POST'}).then(()=>{if(navigator.vibrate)navigator.vibrate(60);status()})}
    function clock(s){s=Math.max(0,Math.floor(s));const h=Math.floor(s/3600),m=Math.floor(s/60)%60,x=s%60;return h+':'+String(m).padStart(2,'0')+':'+String(x).padStart(2,'0')}
    function status(){fetch(q('/status')).then(r=>r.json()).then(j=>{const s=j.status;paused=s.paused;
      document.getElementById('photos').textContent=s.photos;document.getElementById('time').textContent=clock(s.elapsed);
      document.getElementById('mark').textContent=s.marks>0?'⭐ סמן רגע! ('+s.marks+')':'⭐ סמן רגע!';
      document.getElementById('pause').textContent=s.paused?'▶ המשך':'⏸ הפסקה (פסק זמן)';
      let p='';if(s.battery!=null)p+='<span class=pill>🔋 '+Math.round(s.battery*100)+'%</span>';
      if(s.hot)p+='<span class="pill hot">🌡 חם</span>';if(s.paused)p+='<span class="pill paused">בהפסקה</span>';
      document.getElementById('pills').innerHTML=p;
      document.getElementById('msg').textContent=s.finishing?'המשחק הסתיים במצלמה.':'';
      let o='';if(j.court)o+='<polygon points="'+j.court.map(c=>c.join(',')).join(' ')+'" fill="rgba(0,200,0,.12)" stroke="#2ecc71" stroke-width=".004"/>';
      if(j.hoop)o+='<ellipse cx="'+j.hoop[0]+'" cy="'+j.hoop[1]+'" rx="'+(j.hoop[2]/2)+'" ry="'+(j.hoop[2]*0.35)+'" fill=none stroke="#f47321" stroke-width=".004"/>';
      document.getElementById('ov').innerHTML=o;}).catch(()=>{document.getElementById('msg').textContent='אין חיבור למצלמה…'})}
    \(liveScript)
    new Live(document.getElementById('img'),q,250);status();setInterval(status,2000);
    </script></body></html>
    """
}
