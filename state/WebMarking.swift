import Foundation
import Moments
import Trigger

/// What is marked now, sent to the marking page (normalized frame coordinates, top-left origin).
public struct WebMarks: Codable, Equatable {
    public var hoop: [Double]?      // x, y, width
    public var hoop2: [Double]?
    public var ours: [Double]?      // x, y, width, height
    public var theirs: [Double]?

    public init(hoop: HoopMark? = nil, hoop2: HoopMark? = nil, ours: BoundingBox? = nil, theirs: BoundingBox? = nil) {
        self.hoop = hoop.map { [$0.center.x, $0.center.y, $0.width] }
        self.hoop2 = hoop2.map { [$0.center.x, $0.center.y, $0.width] }
        self.ours = ours.map { [$0.x, $0.y, $0.width, $0.height] }
        self.theirs = theirs.map { [$0.x, $0.y, $0.width, $0.height] }
    }
}

/// One change from the marking page.
public enum WebMarkCommand: Equatable {
    case hoop(HoopMark)
    case hoop2(HoopMark)
    case ours(BoundingBox)
    case theirs(BoundingBox)
    case clearHoop, clearHoop2, clearBoard

    /// `/set?what=hoop&x=..&y=..&w=..`, `what=ours&x&y&w&h`, `what=clear&item=hoop|hoop2|board`. Nil if invalid.
    public static func parse(_ q: [String: String]) -> WebMarkCommand? {
        func n(_ k: String) -> Double? { q[k].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        switch q["what"] {
        case "hoop", "hoop2":
            guard let x = n("x"), let y = n("y"), let w = n("w") else { return nil }
            let mark = HoopMark(center: Point(x: x, y: y), width: w)
            guard mark.isValid else { return nil }
            return q["what"] == "hoop" ? .hoop(mark) : .hoop2(mark)
        case "ours", "theirs":
            guard let x = n("x"), let y = n("y"), let w = n("w"), let h = n("h"),
                  x >= 0, y >= 0, w > 0.002, h > 0.002, x + w <= 1.0001, y + h <= 1.0001 else { return nil }
            let box = BoundingBox(x: x, y: y, width: min(w, 1 - x), height: min(h, 1 - y))
            return q["what"] == "ours" ? .ours(box) : .theirs(box)
        case "clear":
            switch q["item"] {
            case "hoop": return .clearHoop
            case "hoop2": return .clearHoop2
            case "board": return .clearBoard
            default: return nil
            }
        default:
            return nil
        }
    }
}

/// The marking page: the camera's picture in full resolution (zoom with two fingers), tap the hoops,
/// drag a rectangle around each score. Served on the setup screen to a second phone, and to the camera
/// iPhone itself (a zoomable view). Same code check as the remote.
public final class WebMarkLogic: HTTPHandling {
    public let code: String
    public var frame: () -> Data?
    public var marks: () -> WebMarks
    public var apply: (WebMarkCommand) -> Void
    private let lock = NSLock()
    private var failures = 0
    private var lockedUntil: TimeInterval = 0
    private var lastFrameRequest: TimeInterval = -.infinity
    private let clock: () -> TimeInterval

    public init(code: String, frame: @escaping () -> Data? = { nil }, marks: @escaping () -> WebMarks = { WebMarks() },
                apply: @escaping (WebMarkCommand) -> Void = { _ in },
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.code = code
        self.frame = frame
        self.marks = marks
        self.apply = apply
        self.clock = clock
    }

    /// The picture was asked for in the last few seconds: only then is it encoded.
    public var isWatched: Bool {
        lock.lock(); defer { lock.unlock() }
        return clock() - lastFrameRequest < 3
    }

    public func handle(_ r: HTTPRequest) -> HTTPResponse {
        if r.path == "/" && r.query["k"] == nil { return html(WebRemoteLogic.loginPage) }
        lock.lock()
        let now = clock()
        if now < lockedUntil {
            lock.unlock()
            return HTTPResponse(status: 429, body: Data("נסו שוב בעוד דקה".utf8))
        }
        guard r.query["k"] == code else {
            failures += 1
            if failures >= 10 { failures = 0; lockedUntil = now + 60 }
            lock.unlock()
            return r.path == "/" ? html(WebRemoteLogic.loginPage.replacingOccurrences(of: "<!--error-->", with: "<p class=err>קוד שגוי</p>"))
                : HTTPResponse(status: 403)
        }
        failures = 0
        if r.path == "/frame.jpg" { lastFrameRequest = now }
        lock.unlock()

        switch (r.method, r.path) {
        case ("GET", "/"):
            return html(Self.page.replacingOccurrences(of: "__CODE__", with: code))
        case ("GET", "/frame.jpg"):
            guard let jpeg = frame() else { return HTTPResponse(status: 404) }
            return HTTPResponse(status: 200, contentType: "image/jpeg", body: jpeg)
        case ("GET", "/marks"):
            guard let data = try? JSONEncoder().encode(marks()) else { return HTTPResponse(status: 500) }
            return HTTPResponse(status: 200, contentType: "application/json", body: data)
        case ("POST", "/set"), ("GET", "/set"):
            guard let c = WebMarkCommand.parse(r.query) else { return HTTPResponse(status: 400) }
            apply(c)
            return HTTPResponse(status: 204)
        default:
            return HTTPResponse(status: 404)
        }
    }

    private func html(_ s: String) -> HTTPResponse {
        HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(s.utf8))
    }

    static let page = """
    <!doctype html><html lang=he dir=rtl><head><meta charset=utf-8><title>סימון · רגעים</title>\(WebRemoteLogic.style)
    <style>
    .view{aspect-ratio:auto;touch-action:pinch-zoom;user-select:none;-webkit-user-select:none}
    .view img{position:static;display:block;width:100%;height:auto}
    .tabs{display:grid;grid-template-columns:repeat(4,1fr);gap:6px;margin:10px 0}
    .tabs button{margin:0;padding:10px 4px;font-size:15px;background:#2a3142}
    .tabs button.on{background:#f47321}
    .tabs button .ok{color:#2ecc71}
    .tools{display:flex;gap:6px}.tools button{margin:0;padding:10px;font-size:15px}
    </style></head><body>
    <h1>סימון הסלים והלוח</h1>
    <div class=tabs>
      <button id=t_hoop onclick="pick('hoop')">סל שלנו <span class=ok id=k_hoop></span></button>
      <button id=t_hoop2 onclick="pick('hoop2')">סל שני <span class=ok id=k_hoop2></span></button>
      <button id=t_ours onclick="pick('ours')">ניקוד שלנו <span class=ok id=k_ours></span></button>
      <button id=t_theirs onclick="pick('theirs')">ניקוד יריבה <span class=ok id=k_theirs></span></button>
    </div>
    <p class=muted id=help></p>
    <div class=view id=view><img id=img alt="התמונה מהמצלמה" draggable=false><svg id=ov viewBox="0 0 1 1" preserveAspectRatio="none"></svg></div>
    <div class=tools>
      <button class=sec id=freeze onclick="toggleFreeze()">⏸ הקפא תמונה</button>
      <button class=sec id=smaller onclick="size(1/1.15)">➖ סל קטן</button>
      <button class=sec id=bigger onclick="size(1.15)">➕ סל גדול</button>
      <button class=stop onclick="clearIt()">מחק</button>
    </div>
    <p class=muted>הגדלה: שתי אצבעות על התמונה. הסימון נשמר מיד במצלמה.</p>
    <p class=muted id=msg></p>
    <script>
    const K='__CODE__';let mode='hoop',marks={},frozen=false,url=null,busy=false,aspect=16/9,drag=null;
    const q=(p)=>p+(p.includes('?')?'&':'?')+'k='+K;const $=(i)=>document.getElementById(i);
    const HELP={hoop:'הקישו על מרכז הטבעת של הסל שלנו (הסל שאנחנו תוקפים בהתחלה).',hoop2:'הקישו על מרכז הטבעת של הסל השני.',
      ours:'גררו מלבן קטן סביב הספרות של הניקוד שלנו בלבד.',theirs:'גררו מלבן קטן סביב הספרות של הניקוד של היריבה בלבד.'};
    function pick(m){mode=m;for(const t of ['hoop','hoop2','ours','theirs'])$('t_'+t).classList.toggle('on',t==m);
      $('help').textContent=HELP[m];const h=m.startsWith('hoop');$('smaller').style.display=$('bigger').style.display=h?'':'none'}
    function send(p){return fetch(q('/set?'+p),{method:'POST'}).then(r=>{if(!r.ok)throw 0;if(navigator.vibrate)navigator.vibrate(40);return load()})
      .catch(()=>{$('msg').textContent='הסימון לא נשמר. נסו שוב.'})}
    function f(x){return x.toFixed(4)}
    function pos(e){const r=$('img').getBoundingClientRect();return [Math.min(1,Math.max(0,(e.clientX-r.left)/r.width)),Math.min(1,Math.max(0,(e.clientY-r.top)/r.height))]}
    const v=$('view');
    v.addEventListener('pointerdown',e=>{if(!e.isPrimary)return;const p=pos(e);
      if(mode.startsWith('hoop')){const w=(marks[mode]||[0,0,0.035])[2];send('what='+mode+'&x='+f(p[0])+'&y='+f(p[1])+'&w='+f(w))}
      else{drag={a:p,b:p};v.setPointerCapture(e.pointerId);draw()}});
    v.addEventListener('pointermove',e=>{if(drag){drag.b=pos(e);draw()}});
    v.addEventListener('pointerup',e=>{if(!drag)return;const a=drag.a,b=drag.b;drag=null;
      const x=Math.min(a[0],b[0]),y=Math.min(a[1],b[1]),w=Math.abs(a[0]-b[0]),h=Math.abs(a[1]-b[1]);
      if(w<0.004||h<0.004){draw();$('msg').textContent='המלבן קטן מדי: גררו מפינה לפינה.';return}
      send('what='+mode+'&x='+f(x)+'&y='+f(y)+'&w='+f(w)+'&h='+f(h)).then(()=>{if(mode=='ours'&&!marks.theirs)pick('theirs')})});
    v.addEventListener('pointercancel',()=>{drag=null;draw()});
    function size(k){const m=marks[mode];if(!m)return;send('what='+mode+'&x='+f(m[0])+'&y='+f(m[1])+'&w='+f(Math.min(0.3,Math.max(0.006,m[2]*k))))}
    function clearIt(){const item=mode.startsWith('hoop')?mode:'board';if(confirm('למחוק את הסימון?'))send('what=clear&item='+item)}
    function toggleFreeze(){frozen=!frozen;$('freeze').textContent=frozen?'▶ תמונה חיה':'⏸ הקפא תמונה'}
    function ring(m,c,n){const rx=m[2]/2,ry=m[2]*aspect*0.18;return '<ellipse cx="'+m[0]+'" cy="'+m[1]+'" rx="'+rx+'" ry="'+ry+'" fill=none stroke="'+c+'" stroke-width=".004"/>'+
      '<text x="'+m[0]+'" y="'+(m[1]-ry-0.01)+'" fill="'+c+'" font-size=".04" text-anchor=middle>'+n+'</text>'}
    function box(m,c){return '<rect x="'+m[0]+'" y="'+m[1]+'" width="'+m[2]+'" height="'+m[3]+'" fill="none" stroke="'+c+'" stroke-width=".003"/>'}
    function draw(){let o='';if(marks.hoop)o+=ring(marks.hoop,'#f47321','1');if(marks.hoop2)o+=ring(marks.hoop2,'#33c3ff','2');
      if(marks.ours)o+=box(marks.ours,'#2ecc71');if(marks.theirs)o+=box(marks.theirs,'#ff6b6b');
      if(drag){const a=drag.a,b=drag.b;o+=box([Math.min(a[0],b[0]),Math.min(a[1],b[1]),Math.abs(a[0]-b[0]),Math.abs(a[1]-b[1])],'#fff')}
      $('ov').innerHTML=o;for(const t of ['hoop','hoop2','ours','theirs'])$('k_'+t).textContent=marks[t]?'✓':''}
    function load(){return fetch(q('/marks')).then(r=>r.json()).then(j=>{marks=j;$('msg').textContent='';draw()})
      .catch(()=>{$('msg').textContent='אין חיבור למצלמה…'})}
    function frame(){if(frozen||busy||document.hidden)return;busy=true;fetch(q('/frame.jpg?t='+Date.now())).then(r=>r.ok?r.blob():null).then(b=>{
      if(b){const u=URL.createObjectURL(b);const i=$('img');i.onload=()=>{if(i.naturalHeight)aspect=i.naturalWidth/i.naturalHeight;draw()};i.src=u;if(url)URL.revokeObjectURL(url);url=u}}).finally(()=>{busy=false})}
    pick('hoop');load();frame();setInterval(load,3000);setInterval(frame,700);
    </script></body></html>
    """
}
