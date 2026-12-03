import Foundation

/// The page a blocked tab is redirected to. Written to Application Support at launch.
enum BlockPage {
    struct Info {
        var host: String
        var url: String
        var title: String
        var reason: String
        var strictSite: String?    // set for hard blocks
        var attempts = 0
        var unlocksLeft = 0
        var wait = 30
        var canCorrect = false
        var situation = ""       // what the recorder thinks set this off
        var evidence = ""
        var plan = ""            // your "then I'll…" for that situation
    }

    nonisolated static let fileURL: URL = {
        let url = AppState.supportDir.appendingPathComponent("blocked.html")
        try? html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }()

    static func url(_ i: Info) -> String {
        var c = URLComponents()
        var items = [URLQueryItem(name: "host", value: i.host), URLQueryItem(name: "reason", value: i.reason),
                     URLQueryItem(name: "url", value: i.url), URLQueryItem(name: "title", value: i.title)]
        if let s = i.strictSite {
            items += [URLQueryItem(name: "strict", value: s), URLQueryItem(name: "attempts", value: "\(i.attempts)"),
                      URLQueryItem(name: "left", value: "\(i.unlocksLeft)"), URLQueryItem(name: "wait", value: "\(i.wait)")]
        }
        if i.canCorrect { items.append(URLQueryItem(name: "correct", value: "1")) }
        if !i.situation.isEmpty {
            items += [URLQueryItem(name: "sit", value: i.situation), URLQueryItem(name: "ev", value: i.evidence),
                      URLQueryItem(name: "plan", value: i.plan)]
        }
        c.queryItems = items
        return fileURL.absoluteString + "#" + (c.percentEncodedQuery ?? "")
    }

    static func isBlockPage(_ url: String) -> Bool { url.hasPrefix(fileURL.absoluteString) }

    private static let html = """
    <!doctype html>
    <html><head><meta charset="utf-8"><title>Blocked · Focus Guard</title>
    <meta name="color-scheme" content="light dark">
    <style>
      :root { --bg:#f6f5f2; --fg:#1d1d1f; --mute:#6e6e73; --card:#fff; --accent:#5b5bd6; --line:rgba(0,0,0,.08); }
      @media (prefers-color-scheme: dark) { :root { --bg:#141416; --fg:#f5f5f7; --mute:#98989d; --card:#1f1f23; --accent:#8b8bff; --line:rgba(255,255,255,.1); } }
      * { box-sizing: border-box; }
      .hint { font-size:12px; color:var(--mute); margin:8px 0 0; }
      body { margin:0; min-height:100vh; display:grid; place-items:center; background:var(--bg); color:var(--fg);
             font: 16px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; }
      .card { background:var(--card); padding:44px 52px; border-radius:24px; max-width:540px; text-align:center;
              box-shadow: 0 1px 2px rgba(0,0,0,.04), 0 12px 40px rgba(0,0,0,.08); }
      h1 { font-size:28px; margin:8px 0 6px; letter-spacing:-.02em; }
      .host { color:var(--accent); }
      .reason { display:inline-block; font-size:13px; padding:4px 12px; border-radius:999px;
                background:color-mix(in srgb, var(--accent) 14%, transparent); color:var(--accent); margin-bottom:20px; }
      .breathe { width:84px; height:84px; margin:4px auto 10px; border-radius:50%;
                 background: radial-gradient(circle, color-mix(in srgb, var(--accent) 55%, transparent), transparent 70%);
                 animation: breathe 8s ease-in-out infinite; }
      @keyframes breathe { 0%,100% { transform: scale(.7); opacity:.6 } 50% { transform: scale(1.15); opacity:1 } }
      .prompt { font-size:15px; margin: 0 0 18px; }
      .steps { text-align:left; margin: 0 auto 20px; padding: 14px 18px; border:1px solid var(--line); border-radius:14px; font-size:14px; color:var(--mute); }
      .steps b { color: var(--fg); font-weight:600; }
      .stat { font-size:13px; color:var(--mute); margin-bottom:18px; }
      .stat b { color:var(--fg); }
      a.btn { display:inline-block; font-size:13px; color:var(--mute); text-decoration:none; padding:7px 14px;
              border:1px solid var(--line); border-radius:999px; margin: 0 4px; }
      a.btn:hover { color:var(--fg); }
      .hidden { display:none; }
      .feel { margin: 4px 0 22px; }
      .feel .q { font-size:13px; color:var(--mute); margin-bottom:8px; }
      .chips { display:flex; flex-wrap:wrap; gap:6px; justify-content:center; }
      .chips a { font-size:13px; text-decoration:none; color:var(--fg); padding:5px 11px; border-radius:999px;
                 border:1px solid var(--line); background:color-mix(in srgb, var(--fg) 3%, transparent); }
      .chips a:hover { border-color: var(--accent); }
      .chips a.on { background: color-mix(in srgb, var(--accent) 18%, transparent); border-color: var(--accent); }
      .thanks { font-size:13px; color:var(--accent); margin-top:8px; min-height:1em; }
      .led { text-align:left; margin: 0 auto 18px; padding: 12px 16px; border-radius:14px; font-size:14px;
             background: color-mix(in srgb, var(--accent) 7%, transparent); }
      .led .k { font-size:12px; color:var(--mute); text-transform:uppercase; letter-spacing:.04em; }
      .led .ev { color:var(--mute); font-size:13px; }
      .led .plan { margin-top:8px; }
      .led a { color:var(--accent); font-size:13px; }
      .head { margin: -8px 0 22px; text-align:left; }
      .head textarea { width:100%; min-height:54px; resize:vertical; font: inherit; font-size:14px; color:var(--fg);
                       background:transparent; border:1px solid var(--line); border-radius:12px; padding:8px 12px; }
      .head textarea:focus { outline:none; border-color: var(--accent); }
      .head .row { display:flex; justify-content:space-between; align-items:center; margin-top:6px; font-size:12px; color:var(--mute); }
      .head .row a { color:var(--accent); text-decoration:none; font-size:13px; }
    </style></head>
    <body><div class="card">
      <div class="breathe"></div>
      <h1><span class="host" id="host">This site</span> is blocked</h1>
      <div class="reason" id="reason"></div>

      <div class="led hidden" id="led">
        <div class="k">What led here</div>
        <div><b id="sit"></b></div>
        <div class="ev" id="ev"></div>
        <div class="plan" id="plan"></div>
      </div>

      <div class="feel">
        <div class="q">What were you feeling just before this?</div>
        <div class="chips" id="chips"></div>
        <div class="thanks" id="thanks"></div>
      </div>

      <div class="head">
        <textarea id="thought" placeholder="What's in your head right now? What were you about to do instead?"></textarea>
        <div class="row"><span id="saved">Only saved on this Mac. You'll see it again in the weekly review.</span><a id="save" href="#">Save</a></div>
      </div>

      <div id="strictBox" class="hidden">
        <p class="prompt">You felt a pull just now. That's a habit loop, not a need — and it fades in about a minute if you don't feed it.</p>
        <div class="steps">
          <b>1. Notice it.</b> Say what you were reaching for: boredom, avoidance, curiosity?<br>
          <b>2. Breathe</b> with the circle, three slow breaths.<br>
          <b>3. Go back</b> to the one thing you were doing before this tab.
        </div>
        <div class="stat" id="stat"></div>
        <a class="btn" id="unlock" href="#">I really need it — unlock…</a>
      </div>

      <div id="smartBox" class="hidden">
        <p class="prompt" id="quote"></p>
        <a class="btn hidden" id="wrong" href="#">This is wrong — it's for work</a>
        <p class="hint hidden" id="wrongHint">Lets you use this site for the next hour and teaches the model.</p>
      </div>
    </div>
    <script>
      const p = new URLSearchParams(location.hash.slice(1));
      const host = p.get('host') || 'This site';
      document.getElementById('host').textContent = host;
      document.getElementById('reason').textContent = p.get('reason') || 'Focus mode is on';
      document.title = host + ' blocked · Focus Guard';
      const feelings = [['bored','😐','bored'],['anxious','😰','anxious'],['stressed','😤','stressed'],['tired','😴','tired'],
                        ['avoiding','🙈','avoiding something'],['curious','🤔','curious'],['lonely','🫥','lonely'],['other','💭','other']];
      const chips = document.getElementById('chips');
      for (const [key, emoji, label] of feelings) {
        const a = document.createElement('a');
        a.textContent = emoji + ' ' + label;
        a.href = 'focusguard://feel?e=' + key + '&site=' + encodeURIComponent(p.get('host') || '') +
                 '&url=' + encodeURIComponent(p.get('url') || '') + '&ctx=' + (p.get('strict') ? 'urge' : 'block');
        a.addEventListener('click', () => {
          chips.querySelectorAll('a').forEach(x => x.classList.remove('on')); a.classList.add('on');
          document.getElementById('thanks').textContent = 'Noted. Naming it takes some of the pull out of it.';
        });
        chips.appendChild(a);
      }
      if (p.get('sit')) {
        document.getElementById('led').classList.remove('hidden');
        document.getElementById('sit').textContent = p.get('sit');
        document.getElementById('ev').textContent = p.get('ev') || '';
        const plan = document.getElementById('plan');
        if (p.get('plan')) {
          plan.innerHTML = 'Your plan: <b></b>';
          plan.querySelector('b').textContent = "I'll " + p.get('plan') + '.';
        } else {
          plan.innerHTML = '<a href="focusguard://review">Make a plan for when this happens →</a>';
        }
      }
      const ta = document.getElementById('thought'), save = document.getElementById('save');
      const setSave = () => { save.href = 'focusguard://thought?site=' + encodeURIComponent(p.get('host') || '') + '&t=' + encodeURIComponent(ta.value.slice(0, 1000)); };
      ta.addEventListener('input', setSave); setSave();
      save.addEventListener('click', (ev) => {
        if (!ta.value.trim()) { ev.preventDefault(); ta.focus(); return; }
        document.getElementById('saved').textContent = 'Saved. Writing it down is half of facing it.';
      });
      if (p.get('strict')) {
        document.getElementById('strictBox').classList.remove('hidden');
        const n = +p.get('attempts') || 1, left = +p.get('left'), wait = +p.get('wait') || 30;
        document.getElementById('stat').innerHTML =
          'Attempts today: <b>' + n + '</b> · Unlocks left: <b>' + Math.max(left,0) + '</b>' +
          (left > 0 ? ' · Next unlock needs a <b>' + wait + 's</b> wait' : '');
        const u = document.getElementById('unlock');
        if (left > 0) u.href = 'focusguard://unlock?site=' + encodeURIComponent(p.get('strict'));
        else { u.textContent = 'No unlocks left today'; u.removeAttribute('href'); }
      } else {
        document.getElementById('smartBox').classList.remove('hidden');
        const q = ["The feed will still be there later. This moment won't.",
                   "One deep hour beats five scattered ones.",
                   "You were about to do something important. Go do it.",
                   "Boredom is the doorway to good ideas."];
        document.getElementById('quote').textContent = q[Math.floor(Math.random()*q.length)];
        if (p.get('correct')) {
          const w = document.getElementById('wrong');
          w.classList.remove('hidden');
          document.getElementById('wrongHint').classList.remove('hidden');
          w.href = 'focusguard://wrong?url=' + encodeURIComponent(p.get('url') || '') + '&title=' + encodeURIComponent(p.get('title') || '');
          w.addEventListener('click', (ev) => {
            ev.preventDefault();
            w.textContent = 'Opening it…';
            const h = location.hash.replace(/&act=wrong/g, '');
            location.hash = (h.length > 1 ? h : '#') + '&act=wrong';
          });
        }
      }
    </script></body></html>
    """
}
