import Foundation
import Moments
import Trigger

/// What is marked now, sent to the marking page (normalized frame coordinates, top-left origin).
public struct WebMarks: Codable, Equatable {
    public var hoop: [Double]?      // x, y, width
    public var hoop2: [Double]?
    public var ours: [Double]?      // x, y, width, height
    public var theirs: [Double]?
    public var court: [[Double]]?   // corners, x, y
    /// The camera is set for a 2-minute test (the start button says so).
    public var trial: Bool?

    public init(hoop: HoopMark? = nil, hoop2: HoopMark? = nil, ours: BoundingBox? = nil, theirs: BoundingBox? = nil,
                court: CourtArea? = nil, trial: Bool = false) {
        self.trial = trial
        self.court = court.map { $0.corners.map { [$0.x, $0.y] } }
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
    case court(CourtArea)
    case clearHoop, clearHoop2, clearBoard, clearCourt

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
        case "court":
            // p=x1,y1;x2,y2;... (3 to 12 corners, inside the frame)
            let corners = (q["p"] ?? "").split(separator: ";").map { pair -> Point? in
                let v = pair.split(separator: ",").compactMap { Double($0) }.filter(\.isFinite)
                return v.count == 2 ? Point(x: v[0], y: v[1]) : nil
            }
            guard (3...12).contains(corners.count), corners.allSatisfy({ $0 != nil }) else { return nil }
            let area = CourtArea(corners: corners.compactMap { $0 })
            return area.isValid ? .court(area) : nil
        case "clear":
            switch q["item"] {
            case "hoop": return .clearHoop
            case "hoop2": return .clearHoop2
            case "board": return .clearBoard
            case "court": return .clearCourt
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
    /// "התחל צילום" pressed on the page.
    public var start: () -> Void
    private let gate: CodeGate

    public init(code: String, frame: @escaping () -> Data? = { nil }, marks: @escaping () -> WebMarks = { WebMarks() },
                apply: @escaping (WebMarkCommand) -> Void = { _ in }, start: @escaping () -> Void = {},
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.code = code
        self.frame = frame
        self.marks = marks
        self.apply = apply
        self.start = start
        gate = CodeGate(code: code, clock: clock)
    }

    /// The picture was asked for in the last few seconds: only then is it encoded.
    public var isWatched: Bool { gate.isWatched }

    public func stream(_ r: HTTPRequest) -> (() -> Data?)? {
        gate.stream(r) { [weak self] in self?.frame() }
    }

    public func handle(_ r: HTTPRequest) -> HTTPResponse {
        if r.path == "/" && r.query["k"] == nil { return html(WebRemoteLogic.loginPage) }
        switch gate.check(r) {
        case .locked: return WebRemoteLogic.lockedResponse
        case .wrong:
            return r.path == "/" ? html(WebRemoteLogic.loginPage.replacingOccurrences(of: "<!--error-->", with: "<p class=err>קוד שגוי</p>"))
                : HTTPResponse(status: 403)
        case .ok: break
        }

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
        case ("POST", "/start"):
            start()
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
    .tabs{display:grid;grid-template-columns:repeat(5,1fr);gap:6px;margin:10px 0}
    .tabs button{margin:0;padding:10px 4px;font-size:15px;background:#2a3142}
    .tabs button.on{background:#f47321}
    .tabs button .ok{color:#2ecc71}
    .tools{display:flex;gap:6px}.tools button{margin:0;padding:10px;font-size:15px}
    </style></head><body>
    <h1>הכנה מהטלפון השני</h1>
    <div class=tabs>
      <button id=t_hoop onclick="pick('hoop')">סל שלנו <span class=ok id=k_hoop></span></button>
      <button id=t_hoop2 onclick="pick('hoop2')">סל שני <span class=ok id=k_hoop2></span></button>
      <button id=t_ours onclick="pick('ours')">ניקוד שלנו <span class=ok id=k_ours></span></button>
      <button id=t_theirs onclick="pick('theirs')">ניקוד יריבה <span class=ok id=k_theirs></span></button>
      <button id=t_court onclick="pick('court')">היקף מגרש <span class=ok id=k_court></span></button>
    </div>
    <p class=muted id=help></p>
    <div class=view id=view><img id=img alt="התמונה מהמצלמה" draggable=false><svg id=ov viewBox="0 0 1 1" preserveAspectRatio="none"></svg></div>
    <div class=tools>
      <button class=sec id=freeze onclick="toggleFreeze()">⏸ הקפא תמונה</button>
      <button class=sec id=smaller onclick="size(1/1.15)">➖ סל קטן</button>
      <button class=sec id=bigger onclick="size(1.15)">➕ סל גדול</button>
      <button class=sec id=undo onclick="undo()">↩ בטל נקודה</button>
      <button class=go id=save onclick="saveCourt()">שמור מגרש</button>
      <button class=stop onclick="clearIt()">מחק</button>
    </div>
    <p class=muted>הגדלה: שתי אצבעות על התמונה. הסימון נשמר מיד במצלמה.</p>
    <p class=muted id=msg></p>
    <button class=big id=start onclick="startGame()">⏺ התחל צילום</button>
    <p class=muted>אחרי ההתחלה הדף הזה הופך לשלט של המשחק. טיפ: "הוסף למסך הבית" בדפדפן, והקישור יעבוד גם במשחק הבא.</p>
    <script>
    const K='__CODE__';let mode='hoop',marks={},frozen=false,url=null,aspect=16/9,drag=null,pts=[];
    const q=(p)=>p+(p.includes('?')?'&':'?')+'k='+K;const $=(i)=>document.getElementById(i);
    const HELP={hoop:'הקישו על מרכז הטבעת של הסל שלנו (הסל שאנחנו תוקפים בהתחלה).',hoop2:'הקישו על מרכז הטבעת של הסל השני.',
      ours:'גררו מלבן קטן סביב הספרות של הניקוד שלנו בלבד.',theirs:'גררו מלבן קטן סביב הספרות של הניקוד של היריבה בלבד.',
      court:'הקישו על פינות המגרש אחת אחרי השנייה (לפחות 3, בדרך כלל 4), ואז "שמור מגרש". שחקנים מחוץ להיקף (קהל, ספסל) לא ייספרו.'};
    const TABS=['hoop','hoop2','ours','theirs','court'];
    function pick(m){mode=m;pts=[];for(const t of TABS)$('t_'+t).classList.toggle('on',t==m);
      $('help').textContent=HELP[m];const h=m.startsWith('hoop'),c=m=='court';$('smaller').style.display=$('bigger').style.display=h?'':'none';
      $('undo').style.display=$('save').style.display=c?'':'none';draw()}
    function undo(){pts.pop();draw()}
    function saveCourt(){if(pts.length<3){$('msg').textContent='צריך לפחות 3 פינות.';return}
      send('what=court&p='+pts.map(p=>f(p[0])+','+f(p[1])).join(';')).then(()=>{pts=[];draw()})}
    function send(p){return fetch(q('/set?'+p),{method:'POST'}).then(r=>{if(!r.ok)throw 0;if(navigator.vibrate)navigator.vibrate(40);return load()})
      .catch(()=>{$('msg').textContent='הסימון לא נשמר. נסו שוב.'})}
    function f(x){return x.toFixed(4)}
    function pos(e){const r=$('img').getBoundingClientRect();return [Math.min(1,Math.max(0,(e.clientX-r.left)/r.width)),Math.min(1,Math.max(0,(e.clientY-r.top)/r.height))]}
    const v=$('view');
    v.addEventListener('pointerdown',e=>{if(!e.isPrimary)return;const p=pos(e);
      if(mode=='court'){if(pts.length<12){pts.push(p);draw()}}
      else if(mode.startsWith('hoop')){const w=(marks[mode]||[0,0,0.035])[2];send('what='+mode+'&x='+f(p[0])+'&y='+f(p[1])+'&w='+f(w))}
      else{drag={a:p,b:p};v.setPointerCapture(e.pointerId);draw()}});
    v.addEventListener('pointermove',e=>{if(drag){drag.b=pos(e);draw()}});
    v.addEventListener('pointerup',e=>{if(!drag)return;const a=drag.a,b=drag.b;drag=null;
      const x=Math.min(a[0],b[0]),y=Math.min(a[1],b[1]),w=Math.abs(a[0]-b[0]),h=Math.abs(a[1]-b[1]);
      if(w<0.004||h<0.004){draw();$('msg').textContent='המלבן קטן מדי: גררו מפינה לפינה.';return}
      send('what='+mode+'&x='+f(x)+'&y='+f(y)+'&w='+f(w)+'&h='+f(h)).then(()=>{if(mode=='ours'&&!marks.theirs)pick('theirs')})});
    v.addEventListener('pointercancel',()=>{drag=null;draw()});
    function size(k){const m=marks[mode];if(!m)return;send('what='+mode+'&x='+f(m[0])+'&y='+f(m[1])+'&w='+f(Math.min(0.3,Math.max(0.006,m[2]*k))))}
    function clearIt(){if(mode=='court'&&pts.length){pts=[];draw();return}
      const item=mode.startsWith('hoop')?mode:mode=='court'?'court':'board';if(confirm('למחוק את הסימון?'))send('what=clear&item='+item)}
    function toggleFreeze(){frozen=!frozen;$('freeze').textContent=frozen?'▶ תמונה חיה':'⏸ הקפא תמונה';
      if(!frozen){live.start();return}
      // freeze: keep the picture now on screen as a still
      const i=$('img');try{const c=document.createElement('canvas');c.width=i.naturalWidth;c.height=i.naturalHeight;
        c.getContext('2d').drawImage(i,0,0);live.stop();i.src=c.toDataURL('image/jpeg',0.9)}catch(e){live.stop()}}
    function ring(m,c,n){const rx=m[2]/2,ry=m[2]*aspect*0.18;return '<ellipse cx="'+m[0]+'" cy="'+m[1]+'" rx="'+rx+'" ry="'+ry+'" fill=none stroke="'+c+'" stroke-width=".004"/>'+
      '<text x="'+m[0]+'" y="'+(m[1]-ry-0.01)+'" fill="'+c+'" font-size=".04" text-anchor=middle>'+n+'</text>'}
    function box(m,c){return '<rect x="'+m[0]+'" y="'+m[1]+'" width="'+m[2]+'" height="'+m[3]+'" fill="none" stroke="'+c+'" stroke-width=".003"/>'}
    function poly(c,col,closed){if(!c.length)return '';const s=c.map(p=>p[0]+','+p[1]).join(' ');
      return (closed?'<polygon points="'+s+'" fill="rgba(46,204,113,.12)"':'<polyline points="'+s+'" fill=none')+' stroke="'+col+'" stroke-width=".004"/>'+
        c.map(p=>'<circle cx="'+p[0]+'" cy="'+p[1]+'" r=".008" fill="'+col+'"/>').join('')}
    function draw(){let o='';if(marks.court&&!(mode=='court'&&pts.length))o+=poly(marks.court,'#2ecc71',true);if(pts.length)o+=poly(pts,'#fff',pts.length>2);if(marks.hoop)o+=ring(marks.hoop,'#f47321','1');if(marks.hoop2)o+=ring(marks.hoop2,'#33c3ff','2');
      if(marks.ours)o+=box(marks.ours,'#2ecc71');if(marks.theirs)o+=box(marks.theirs,'#ff6b6b');
      if(drag){const a=drag.a,b=drag.b;o+=box([Math.min(a[0],b[0]),Math.min(a[1],b[1]),Math.abs(a[0]-b[0]),Math.abs(a[1]-b[1])],'#fff')}
      $('ov').innerHTML=o;for(const t of TABS)$('k_'+t).textContent=marks[t]?'✓':''}
    function startLabel(){$('start').textContent=marks.trial?'⏱ התחל בדיקה (2 דק׳)':'⏺ התחל צילום'}
    function startGame(){if(!confirm(marks.trial?'להתחיל בדיקה של 2 דקות?':'להתחיל לצלם את המשחק?'))return;
      $('start').disabled=true;$('start').textContent='מתחיל…';live.stop();
      fetch(q('/start'),{method:'POST'}).then(r=>{if(!r.ok)throw 0;const t0=Date.now();
        const w=setInterval(()=>{fetch(q('/status')).then(r=>{if(r.ok){clearInterval(w);location.replace(q('/'))}}).catch(()=>{});
          if(Date.now()-t0>25000){clearInterval(w);$('start').disabled=false;startLabel();live.start();
            $('msg').textContent='הצילום לא התחיל. בדקו מה כתוב על מסך האייפון.'}},1000)})
      .catch(()=>{$('start').disabled=false;startLabel();live.start();$('msg').textContent='אין חיבור למצלמה…'})}
    function load(){return fetch(q('/marks')).then(r=>r.json()).then(j=>{marks=j;$('msg').textContent='';if(!$('start').disabled)startLabel();draw()})
      .catch(()=>{$('msg').textContent='אין חיבור למצלמה…'})}
    \(WebRemoteLogic.liveScript)
    const live=new Live($('img'),q,400,()=>{const i=$('img');if(i.naturalHeight&&Math.abs(i.naturalWidth/i.naturalHeight-aspect)>0.01){aspect=i.naturalWidth/i.naturalHeight;draw()}});
    pick('hoop');load();setInterval(load,3000);
    </script></body></html>
    """
}
