import Foundation

/// 内网网页版：同 Wi-Fi 下任何设备打开 http://<Mac的IP>:8787/ 就能看
/// 界面按 iPhone「体温桥」的三选项卡样式做，数据来自本机 /latest
enum Dashboard {
    static let html = #"""
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, maximum-scale=1">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<meta name="theme-color" content="#05060a">
<title>守夜中继</title>
<style>
  :root {
    color-scheme: dark;
    --pink: #ff375f;
    --cyan: #64d2ff;
    --orange: #ff9f0a;
    --green: #32d74b;
    --teal: #40c8e0;
    --dim: rgba(255,255,255,.45);
    --dim2: rgba(255,255,255,.35);
    --glass: linear-gradient(150deg, rgba(255,255,255,.09), rgba(255,255,255,.03));
    --line: rgba(255,255,255,.06);
  }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  html, body { margin: 0; min-height: 100%; }
  body {
    font: 15px/1.42 -apple-system, "SF Pro Text", "PingFang SC", system-ui, sans-serif;
    color: #fff;
    background: linear-gradient(#0d0f17, #050509) fixed;
    padding-bottom: calc(76px + env(safe-area-inset-bottom));
    overscroll-behavior-y: none;
  }
  .nav {
    position: sticky; top: 0; z-index: 20;
    padding: calc(8px + env(safe-area-inset-top)) 16px 10px;
    text-align: center; font-size: 17px; font-weight: 600; letter-spacing: .2px;
    background: rgba(8,9,14,.74);
    -webkit-backdrop-filter: blur(18px); backdrop-filter: blur(18px);
    border-bottom: .5px solid rgba(255,255,255,.07);
  }
  .nav .right {
    position: absolute; right: 16px; bottom: 10px;
    font-size: 15px; font-weight: 500; color: rgba(255,255,255,.55);
  }
  main { padding: 16px 16px 8px; max-width: 560px; margin: 0 auto; }
  .tab { display: none; }
  .tab.on { display: flex; flex-direction: column; gap: 14px; }

  .card {
    background: var(--glass); border: .5px solid var(--line);
    border-radius: 18px; padding: 14px;
    -webkit-backdrop-filter: blur(20px); backdrop-filter: blur(20px);
  }

  .strip {
    display: flex; align-items: center; gap: 8px;
    padding: 10px 14px; border-radius: 999px;
    background: var(--glass); border: .5px solid var(--line);
    font-size: 13px; font-weight: 600;
  }
  .strip .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--green); flex: none; }
  .strip .dot.warn { background: var(--orange); }
  .strip .r { margin-left: auto; font-weight: 400; font-size: 12px; color: var(--dim); }

  .vitals { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; }
  .metric {
    display: flex; flex-direction: column; gap: 4px; padding: 10px; border-radius: 16px;
    background: var(--glass); border: .5px solid var(--line); min-width: 0;
  }
  .metric .k { font-size: 11px; color: var(--dim); }
  .metric .row { display: flex; align-items: baseline; gap: 2px; }
  .metric .v {
    font-size: 26px; font-weight: 600; letter-spacing: -.8px;
    font-variant-numeric: tabular-nums; line-height: 1.1; white-space: nowrap;
  }
  .metric .u { font-size: 10px; color: var(--dim); }
  .metric .s {
    font-size: 9px; color: var(--dim2);
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .pink { color: var(--pink); } .cyan { color: var(--cyan); }
  .orange { color: var(--orange); } .green { color: var(--green); }
  .teal { color: var(--teal); } .red { color: #ff453a; }

  .verdict .head { display: flex; align-items: baseline; gap: 8px; }
  .verdict .title { font-size: 17px; font-weight: 600; }
  .verdict .conf { margin-left: auto; font-size: 12px; color: var(--dim); }
  .verdict .detail { font-size: 13px; color: rgba(255,255,255,.7); margin-top: 6px; }
  .verdict .advice { font-size: 11px; color: var(--dim); margin-top: 3px; }

  .h { display: flex; align-items: baseline; gap: 8px; }
  .h .t { font-size: 12px; font-weight: 600; color: rgba(255,255,255,.7); letter-spacing: .2px; }
  .h .r { margin-left: auto; font-size: 11px; color: var(--dim); }

  .kv { display: flex; justify-content: space-between; font-size: 13px; padding: 5px 0; }
  .kv span:first-child { color: var(--dim); }
  .kv span:last-child { font-variant-numeric: tabular-nums; }

  .sounds { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  .sound { padding: 14px; border-radius: 14px; background: rgba(255,255,255,.05); }
  .sound .k { font-size: 11px; color: var(--dim); }
  .sound .row { display: flex; align-items: baseline; gap: 3px; margin-top: 2px; }
  .sound .v {
    font-size: 40px; font-weight: 700; letter-spacing: -1.5px;
    font-variant-numeric: tabular-nums;
  }
  .sound .u { font-size: 12px; color: var(--dim2); }
  .note { font-size: 11px; color: rgba(255,255,255,.4); line-height: 1.5; }

  .inputRow { display: flex; align-items: baseline; gap: 6px; margin-top: 8px; }
  .inputRow input {
    flex: 1; min-width: 0; background: rgba(255,255,255,.06); border: .5px solid var(--line);
    border-radius: 12px; color: #fff;
    font: 500 28px/1.1 -apple-system, system-ui, sans-serif;
    padding: 9px 12px; outline: none; font-variant-numeric: tabular-nums;
  }
  .inputRow input::placeholder { color: rgba(255,255,255,.25); }
  .chips { display: flex; gap: 8px; margin-top: 10px; }
  .chip {
    flex: 1; padding: 10px 0; text-align: center; border-radius: 11px;
    background: rgba(255,255,255,.06); border: .5px solid var(--line);
    font-size: 14px; color: rgba(255,255,255,.85); cursor: pointer; user-select: none;
  }
  .chip:active { background: rgba(255,255,255,.14); }
  .chip.go { background: var(--orange); color: #1a1000; font-weight: 600; border-color: transparent; }

  .toast {
    position: fixed; left: 50%; bottom: calc(96px + env(safe-area-inset-bottom));
    transform: translate(-50%, 12px); opacity: 0; pointer-events: none;
    background: rgba(40,40,46,.94); color: #fff; font-size: 13px;
    padding: 9px 16px; border-radius: 999px; transition: .22s; z-index: 40;
    -webkit-backdrop-filter: blur(12px); backdrop-filter: blur(12px);
  }
  .toast.on { opacity: 1; transform: translate(-50%, 0); }

  .logline {
    font-size: 12px; color: rgba(255,255,255,.62); padding: 6px 0;
    border-bottom: .5px solid rgba(255,255,255,.05); display: flex; gap: 8px;
  }
  .logline time { color: var(--dim2); font-variant-numeric: tabular-nums; flex: none; }

  nav.tabs {
    position: fixed; left: 0; right: 0; bottom: 0; z-index: 30;
    display: flex; justify-content: space-around;
    padding: 8px 0 calc(6px + env(safe-area-inset-bottom));
    background: rgba(10,11,16,.84); border-top: .5px solid rgba(255,255,255,.08);
    -webkit-backdrop-filter: blur(20px); backdrop-filter: blur(20px);
  }
  nav.tabs button {
    background: none; border: 0; color: rgba(255,255,255,.42); cursor: pointer;
    font: 10px/1.2 -apple-system, "PingFang SC", system-ui, sans-serif;
    display: flex; flex-direction: column; align-items: center; gap: 3px;
    padding: 4px 18px;
  }
  nav.tabs button.on { color: #fff; }
  nav.tabs svg { width: 24px; height: 24px; }
</style>
</head>
<body>

<div class="nav">
  <span id="navTitle">守夜中继</span>
  <span class="right" id="navRight">开始</span>
</div>

<main>
  <section class="tab on" id="tab-night">
    <div class="strip">
      <span class="dot" id="dot"></span>
      <span id="stripText">正在连 Mac…</span>
      <span class="r" id="stripRight"></span>
    </div>

    <div class="vitals">
      <div class="metric"><div class="k">心率</div>
        <div class="row"><span class="v pink" id="v-hr">--</span><span class="u">bpm</span></div>
        <div class="s" id="s-hr">—</div></div>
      <div class="metric"><div class="k">血氧</div>
        <div class="row"><span class="v cyan" id="v-spo2">--</span><span class="u">%</span></div>
        <div class="s" id="s-spo2">—</div></div>
      <div class="metric"><div class="k">体温</div>
        <div class="row"><span class="v orange" id="v-temp">--</span><span class="u">°C</span></div>
        <div class="s" id="s-temp">—</div></div>
    </div>

    <div class="card verdict">
      <div class="head">
        <span class="title green" id="vdTitle">还没判定</span>
        <span class="conf" id="vdConf"></span>
      </div>
      <div class="detail" id="vdDetail">先敲一个体温计读数，再戴上手表</div>
      <div class="advice" id="vdAdvice">这里只跑规则，不调用模型</div>
    </div>

    <div class="card">
      <div class="h"><span class="t">手腕皮温</span><span class="r" id="wristRight">等今晚第一觉</span></div>
      <div class="kv" style="margin-top:6px"><span>手腕当前</span><span id="wristNow">—</span></div>
      <div class="kv"><span>校准偏置</span><span id="wristOff">—</span></div>
      <div class="kv"><span>换算后体温</span><span id="wristSum">—</span></div>
      <div class="note" style="margin-top:6px">苹果只在睡着时采手腕温度，一晚一个值；这里显示「手腕 + 你的个人偏置」，偏置由你输入的体温计读数自动算。</div>
    </div>

    <div class="card">
      <div class="h"><span class="t">体温</span><span class="r">手输一次，就自动校准</span></div>
      <div class="inputRow">
        <input id="tempInput" inputmode="decimal" placeholder="37.4" autocomplete="off">
        <span style="font-size:13px;color:rgba(255,255,255,.45)">°C</span>
      </div>
      <div class="chips">
        <div class="chip" onclick="step(-0.1)">−0.1</div>
        <div class="chip" onclick="step(0.1)">+0.1</div>
        <div class="chip go" onclick="submitTemp()">记下</div>
      </div>
      <div class="note" style="margin-top:8px">写进 Mac，等于在手机上按了一次「记下」，会拿它去校准手腕偏置。</div>
    </div>

    <div class="card">
      <div class="h"><span class="t">报警</span></div>
      <div class="note" style="margin-top:6px">体温 ≥37.3 变橙、≥38.5 变红；心率 ≥130 或 &lt;45、血氧 ≤90 直接算越线。网页只负责看，响铃和震动在 iPhone 和手表上。</div>
    </div>
  </section>

  <section class="tab" id="tab-sound">
    <div class="card">
      <div class="h"><span class="t">今晚的声音</span><span class="r" id="soundRight">—</span></div>
      <div class="sounds" style="margin-top:10px">
        <div class="sound"><div class="k">咳嗽</div>
          <div class="row"><span class="v orange" id="v-cough">--</span><span class="u">次</span></div></div>
        <div class="sound"><div class="k">擤鼻涕</div>
          <div class="row"><span class="v teal" id="v-nose">--</span><span class="u">次</span></div></div>
      </div>
      <div class="note" id="lastSound" style="margin-top:10px">最近一次：还没有</div>
    </div>
    <div class="note">手表用麦克风听音量，只在表上判「这一下是短促咳声还是拖长的摩擦声」，只把次数和发生时间发出来。录音文件不保存、不上传，判完就丢。它分不清咳嗽和喷嚏，也分不清擤鼻涕和清嗓子，只能当个大概次数给妈妈看。</div>
  </section>

  <section class="tab" id="tab-log">
    <div class="card">
      <div class="h"><span class="t">链路</span><span class="r" id="logRight"></span></div>
      <div class="kv" style="margin-top:6px"><span>Mac</span><span id="l-mac">—</span></div>
      <div class="kv"><span>最近一包</span><span id="l-ts">—</span></div>
      <div class="kv"><span>心率</span><span id="l-hr">—</span></div>
      <div class="kv"><span>血氧</span><span id="l-spo2">—</span></div>
      <div class="kv"><span>体温</span><span id="l-temp">—</span></div>
      <div class="kv"><span>手腕皮温</span><span id="l-wabs">—</span></div>
      <div class="kv"><span>校准偏置</span><span id="l-toff">—</span></div>
    </div>
    <div class="card">
      <div class="h"><span class="t">读数变化</span><span class="r">只记这个页面打开以后</span></div>
      <div id="logList" style="margin-top:6px"><div class="note">还没有变化</div></div>
    </div>
  </section>
</main>

<nav class="tabs">
  <button class="on" data-tab="night" onclick="showTab('night')">
    <svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 21s-7.5-4.7-9.3-9A5.2 5.2 0 0 1 12 6.6 5.2 5.2 0 0 1 21.3 12C19.5 16.3 12 21 12 21z"/></svg>
    <span>守夜</span>
  </button>
  <button data-tab="sound" onclick="showTab('sound')">
    <svg viewBox="0 0 24 24" fill="currentColor"><rect x="2.6" y="10" width="2.4" height="4" rx="1.2"/><rect x="7" y="7" width="2.4" height="10" rx="1.2"/><rect x="11.4" y="4" width="2.4" height="16" rx="1.2"/><rect x="15.8" y="8" width="2.4" height="8" rx="1.2"/><rect x="20.2" y="10.6" width="1.6" height="2.8" rx=".8"/></svg>
    <span>声音</span>
  </button>
  <button data-tab="log" onclick="showTab('log')">
    <svg viewBox="0 0 24 24" fill="currentColor"><rect x="3" y="5" width="18" height="2.2" rx="1.1"/><rect x="3" y="10.9" width="18" height="2.2" rx="1.1"/><rect x="3" y="16.8" width="12" height="2.2" rx="1.1"/></svg>
    <span>记录</span>
  </button>
</nav>

<div class="toast" id="toast"></div>

<script>
var $ = function (id) { return document.getElementById(id); };
var TITLES = { night: '守夜中继', sound: '声音', log: '记录' };
var current = 'night';

function showTab(name) {
  current = name;
  var secs = document.querySelectorAll('.tab');
  for (var i = 0; i < secs.length; i++) secs[i].classList.toggle('on', secs[i].id === 'tab-' + name);
  var btns = document.querySelectorAll('nav.tabs button');
  for (var j = 0; j < btns.length; j++) btns[j].classList.toggle('on', btns[j].dataset.tab === name);
  $('navTitle').textContent = TITLES[name];
  $('navRight').style.display = name === 'night' ? '' : 'none';
  window.scrollTo(0, 0);
}

function toast(msg) {
  var t = $('toast');
  t.textContent = msg;
  t.classList.add('on');
  clearTimeout(t._t);
  t._t = setTimeout(function () { t.classList.remove('on'); }, 1600);
}

function ago(sec) {
  if (sec == null) return '—';
  if (sec < 60) return Math.max(0, Math.round(sec)) + ' 秒前';
  if (sec < 3600) return Math.round(sec / 60) + ' 分钟前';
  return Math.round(sec / 3600) + ' 小时前';
}

var last = null;
var logRows = [];

function render(d) {
  var now = Date.now() / 1000;
  var age = d.ts ? now - d.ts : null;
  var stale = age === null || age > 30;

  $('dot').className = 'dot' + (stale ? ' warn' : '');
  if (age === null) {
    $('stripText').textContent = '等手表发第一包';
    $('stripRight').textContent = 'Mac 在，没数据';
  } else if (stale) {
    $('stripText').textContent = 'Mac 在线 · 数据停更';
    $('stripRight').textContent = ago(age);
  } else {
    $('stripText').textContent = 'Mac 在线 · 数据在传';
    $('stripRight').textContent = ago(age);
  }

  var t = d.temp;
  $('v-hr').textContent = d.hr != null ? Math.round(d.hr) : '--';
  $('v-spo2').textContent = d.spo2 != null ? Math.round(d.spo2) : '--';
  $('v-temp').textContent = t != null ? t.toFixed(1) : '--';
  $('s-hr').textContent = d.hr != null ? '实时' : '—';
  $('s-spo2').textContent = d.spo2 != null ? '实时' : '—';
  $('s-temp').textContent = t != null ? (d.wabs != null ? '腕 ' + d.wabs.toFixed(1) : '读数') : '—';

  var level = t == null ? -1 : (t >= 38.5 ? 2 : (t >= 37.3 ? 1 : 0));
  var vt = $('vdTitle');
  vt.className = 'title ' + (level === 2 ? 'red' : level === 1 ? 'orange' : 'green');
  vt.textContent = level < 0 ? '还没判定' : level === 2 ? '高烧' : level === 1 ? '发烧' : '正常';

  if (t != null) {
    var bits = ['体温 ' + t.toFixed(1) + '℃'];
    if (d.wabs != null && d.toff != null) bits.push('手腕 ' + d.wabs.toFixed(1) + ' + 校准 ' + d.toff.toFixed(2));
    if (d.hr != null) bits.push('心率 ' + Math.round(d.hr));
    $('vdDetail').textContent = bits.join(' · ');
    $('vdAdvice').textContent = level === 2 ? '按高热处理：退烧药、补液，必要时联系医生'
      : (level === 1 ? '多喝温水，过半小时再量一次' : '读数正常，继续观察');
  } else {
    $('vdDetail').textContent = '先敲一个体温计读数，再戴上手表';
    $('vdAdvice').textContent = '这里只跑规则，不调用模型';
  }

  $('wristNow').textContent = d.wabs != null ? d.wabs.toFixed(2) + ' ℃' : '—';
  $('wristOff').textContent = d.toff != null ? (d.toff >= 0 ? '+' : '') + d.toff.toFixed(2) : '—';
  $('wristSum').textContent = (d.wabs != null && d.toff != null) ? (d.wabs + d.toff).toFixed(1) + ' ℃' : '—';
  $('wristRight').textContent = d.wabs != null ? '今晚' : '等今晚第一觉';

  $('v-cough').textContent = d.cough != null ? Math.round(d.cough) : '--';
  $('v-nose').textContent = d.nose != null ? Math.round(d.nose) : '--';
  $('soundRight').textContent = age === null ? '—' : ago(age);
  $('lastSound').textContent = '最近一次：' + (d.evt || '还没有');

  $('l-mac').textContent = age === null ? '没数据' : (stale ? '在线（停更）' : '在线');
  $('l-ts').textContent = d.ts ? new Date(d.ts * 1000).toLocaleTimeString('zh-CN', { hour12: false }) : '—';
  $('l-hr').textContent = d.hr != null ? Math.round(d.hr) + ' bpm' : '—';
  $('l-spo2').textContent = d.spo2 != null ? Math.round(d.spo2) + ' %' : '—';
  $('l-temp').textContent = t != null ? t.toFixed(1) + ' ℃' : '—';
  $('l-wabs').textContent = d.wabs != null ? d.wabs.toFixed(1) + ' ℃' : '—';
  $('l-toff').textContent = d.toff != null ? (d.toff >= 0 ? '+' : '') + d.toff.toFixed(2) : '—';
  $('logRight').textContent = age === null ? '' : ago(age);

  if (last) {
    var ch = [];
    if (last.temp !== d.temp && d.temp != null) {
      ch.push('体温 ' + (last.temp != null ? last.temp.toFixed(1) : '—') + ' → ' + d.temp.toFixed(1) + '℃');
    }
    if (last.hr !== d.hr && d.hr != null) ch.push('心率 ' + Math.round(d.hr));
    if (last.cough !== d.cough && d.cough != null) ch.push('咳嗽 ' + d.cough + ' 次');
    if (last.nose !== d.nose && d.nose != null) ch.push('擤鼻涕 ' + d.nose + ' 次');
    if (ch.length) pushLog(ch.join('　'));
  }
  last = d;
}

function pushLog(text) {
  var t = new Date().toLocaleTimeString('zh-CN', { hour12: false });
  logRows.unshift({ t: t, text: text });
  if (logRows.length > 40) logRows.pop();
  var out = '';
  for (var i = 0; i < logRows.length; i++) {
    out += '<div class="logline"><time>' + logRows[i].t + '</time><span>' + logRows[i].text + '</span></div>';
  }
  $('logList').innerHTML = out;
}

function tick() {
  fetch('/latest?t=' + Date.now(), { cache: 'no-store' })
    .then(function (r) { if (!r.ok) throw new Error('bad'); return r.json(); })
    .then(render)
    .catch(function () {
      $('dot').className = 'dot warn';
      $('stripText').textContent = '连不上 Mac';
      $('stripRight').textContent = '检查 Wi-Fi';
    });
}

function step(delta) {
  var el = $('tempInput');
  var v = parseFloat(el.value);
  var base = isNaN(v) ? (last && last.temp != null ? last.temp : 37.0) : v;
  el.value = (Math.round((base + delta) * 10) / 10).toFixed(1);
}

function submitTemp() {
  var el = $('tempInput');
  var v = parseFloat(el.value);
  if (isNaN(v) || v < 33 || v > 43) { toast('输入一个 33–43 之间的体温'); return; }
  fetch('/vitals?temp=' + v.toFixed(1), { cache: 'no-store' })
    .then(function (r) { return r.json(); })
    .then(function (d) {
      if (d.ok) { toast('已记下 ' + v.toFixed(1) + '℃，正在校准'); el.blur(); }
      else toast('Mac 没接受：' + (d.error || '未知原因'));
    })
    .catch(function () { toast('没连上 Mac'); });
}

$('navRight').onclick = function () {
  toast('开始 / 停止守夜要在 iPhone 的「体温桥」里点');
};

tick();
setInterval(tick, 2000);
</script>
</body>
</html>
"""#
}
