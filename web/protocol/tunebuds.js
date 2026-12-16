// TuneBuds / AB Mate protocol engine (Bluetrum), loaded by the app at runtime.
// Ported from CyanBridge TuneBudsProtocol.kt / TuneBudsSession.kt (Apache-2.0).
//
// The app only moves bytes over Bluetooth; everything protocol-level lives here and can be changed by
// editing this file in GitHub. The app reloads it on the next connection.
//
// Provided by the app (global `native`):
//   native.write(bytes:number[], reliable:bool) -> Promise   one BLE write to FF17
//   native.status(partial)        merge fields into the status shown in the app
//   native.photo(bytes)           a complete JPEG (AI-button or requested photo)
//   native.photoProgress(obj)     {bytes, chunks, seconds, inProgress}
//   native.wake(mode)             glasses wake word / AI gesture
//   native.mic(bytes)             one Opus packet from the glasses microphone
//   native.log(level, msg)        'i' | 'w' | 'e'
//   native.settings()             {requestTimeout, blePhotoTimeout, blePhotoRetry, strictPhotoEnd,
//                                  syncTimeOnConnect, packetOverride, maxWrite}
//   setTimeout / clearTimeout
// Exposed to the app (global `TuneBuds`): see the bottom of this file.

(function () {
  'use strict';

  const VERSION = '1.1.0';
  const HEADER = 5;
  const DEFAULT_PACKET = 20;

  // ---- configuration (edit freely) ----------------------------------------------------------
  const CONFIG = {
    // Device-info queries per request. Each request must fit ONE 20-byte frame on these glasses:
    // 5 header + 2 bytes per type → at most 7 types.
    initQueries: [[0xFF, 0xA0], [0x01], [0x02, 0x86, 0x85], [0x82, 0xA3]],
    // Long commands (Wi-Fi config): try one big BLE write first, then fragments.
    singleFrameFirst: true,
    // Commands after the info queries.
    initSteps: ['syncTime', 'workState', 'counts', 'cameraInfo'],
    closeCameraRetries: 15,
    fileManagerAttempts: 30,
  };

  const CMD = {
    deviceInfo: 0x27, cameraCoprocessorInfo: 0xE0, cameraOn: 0xE1, cameraClose: 0xE2, aiPicture: 0xE3,
    startVideo: 0xE4, startAudio: 0xE5, configureWifi: 0xE6, fileManager: 0xE7, startRtsp: 0xE8,
    coprocessorVersion: 0xE9, storage: 0xEA, wifiState: 0xEC, mediaCounts: 0xEF, setTime: 0xF0,
    p2pAddress: 0xF2, workState: 0xF6, aiChatState: 0xB0, aiRecordData: 0xB2,
  };
  const INFO = { battery: 0x01, firmware: 0x02, maxPacket: 0xFF, aiKit: 0xA0, serial: 0x85, model: 0x86,
                 videoLimit: 0x82, wifiSupport: 0xA3 };
  const TYPE = { request: 1, response: 2, notification: 3 };
  const WORK = { connected: 0x03, download: 0x0D };

  const log = (m) => native.log('i', m);
  const warn = (m) => native.log('w', m);
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const hex = (n) => '0x' + n.toString(16).toUpperCase().padStart(2, '0');

  // ---- byte helpers --------------------------------------------------------------------------
  const u32 = (b, o) => (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) >>> 0;
  const utf8 = (s) => {
    const out = [];
    for (const ch of s) {
      let c = ch.codePointAt(0);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0x10000) out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else out.push(0xF0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return out;
  };
  const decodeUtf8 = (b) => {
    let s = '';
    for (let i = 0; i < b.length;) {
      const c = b[i++];
      if (c < 0x80) s += String.fromCharCode(c);
      else if (c < 0xE0) s += String.fromCharCode(((c & 31) << 6) | (b[i++] & 63));
      else if (c < 0xF0) s += String.fromCharCode(((c & 15) << 12) | ((b[i++] & 63) << 6) | (b[i++] & 63));
      else { const cp = ((c & 7) << 18) | ((b[i++] & 63) << 12) | ((b[i++] & 63) << 6) | (b[i++] & 63); s += String.fromCodePoint(cp); }
    }
    return s;
  };
  const str = (b) => { const s = decodeUtf8(b).replace(/\0/g, '').trim(); return s || null; };
  const status = (p) => (p.length ? p[0] : null);

  // ---- framing -------------------------------------------------------------------------------
  let hostSeq = 0;
  function encode(command, payload, maxPacket) {
    const maxPayload = Math.max(1, maxPacket - HEADER);
    const count = payload.length === 0 ? 1 : Math.ceil(payload.length / maxPayload);
    if (count > 16) throw new Error('命令需要超过 16 个分片');
    const frames = [];
    for (let i = 0; i < count; i++) {
      const frag = payload.slice(i * maxPayload, (i + 1) * maxPayload);
      frames.push([hostSeq, command, TYPE.request, (((count - 1) & 15) << 4) | (i & 15), frag.length].concat(frag));
      hostSeq = (hostSeq + 1) & 15;
    }
    return frames;
  }

  // Splits the BLE stream into frames and reassembles fragments. Skips 55 AA … A5 5A envelopes.
  const decoder = {
    buf: [], expected: null, asm: null, malformed: 0,
    reset() { this.buf = []; this.expected = null; this.asm = null; this.malformed = 0; },
    push(chunk) {
      for (let i = 0; i < chunk.length; i++) this.buf.push(chunk[i]);
      const out = [];
      let c = 0;
      const b = this.buf;
      while (b.length - c >= HEADER) {
        if (b[c] === 0x55 && b[c + 1] === 0xAA) {
          let end = -1;
          for (let j = c + 2; j < b.length - 1; j++) if (b[j] === 0xA5 && b[j + 1] === 0x5A) { end = j; break; }
          if (end < 0) break;
          c = end + 2; continue;
        }
        const type = b[c + 2];
        if (type < 1 || type > 3) { this.malformed++; c++; continue; }
        const size = HEADER + b[c + 4];
        if (b.length - c < size) break;
        const f = b.slice(c, c + size);
        c += size;
        const done = this.accept(f, type);
        if (done) out.push(done);
      }
      if (c > 0) this.buf = b.slice(c);
      return out;
    },
    accept(f, type) {
      const seq = f[0] & 15;
      if (this.expected !== null && this.expected !== seq) this.malformed++;
      this.expected = (seq + 1) & 15;
      const command = f[1], total = ((f[3] >> 4) & 15) + 1, index = f[3] & 15, payload = f.slice(HEADER);
      if (index >= total) { this.malformed++; this.asm = null; return null; }
      if (this.asm) {
        const a = this.asm;
        if (a.command === command && a.type === type && a.total === total && index === a.next) {
          a.payload = a.payload.concat(payload); a.next++;
          if (index === total - 1) { this.asm = null; return { seq: a.seq, command, type, payload: a.payload }; }
          return null;
        }
        this.malformed++; this.asm = null; // lost fragment: keep this frame
      }
      if (index !== 0) { this.malformed++; return null; }
      if (total === 1) return { seq, command, type, payload };
      this.asm = { command, type, total, next: 1, payload, seq };
      return null;
    },
  };

  // ---- E3 photo assembler --------------------------------------------------------------------
  const photo = {
    bytes: [], start: null, chunks: 0, error: null,
    reset() { this.bytes = []; },
    endsEOI(d) { return d.length >= 4 && d[d.length - 2] === 0xFF && d[d.length - 1] === 0xD9; },
    append(p, strictEnd) {
      this.error = null;
      const st = p[0];
      if (st === undefined) return null;
      if (st > 1) { this.reset(); return null; }
      const size = p.length - 1;
      if (!strictEnd && st === 0 && size === 4 && this.endsEOI(this.bytes)) {
        const total = u32(p, 1), cur = this.bytes; this.reset();
        if (total === cur.length) return cur;
        this.error = `末帧长度 ${total} ≠ 已收 ${cur.length}`; return null;
      }
      if (this.bytes.length === 0 && (size === 0 || p[1] !== 0xFF)) return null;
      if ((this.bytes.length === 0 && size >= 2 && p[2] !== 0xD8) || (this.bytes.length === 1 && size >= 1 && p[1] !== 0xD8)) { this.reset(); return null; }
      if (this.bytes.length + size > 8 * 1024 * 1024) { this.reset(); return null; }
      for (let i = 1; i < p.length; i++) this.bytes.push(p[i]);
      if (st === 1) return null;
      const cur = this.bytes; this.reset();
      if (this.endsEOI(cur)) return cur;
      if (!strictEnd) this.error = `末帧没有 JPEG 结束标记，已收 ${cur.length}`;
      return null;
    },
  };

  // ---- session -------------------------------------------------------------------------------
  let packetSize = DEFAULT_PACKET;
  let maxWrite = 20;
  let waiters = [];
  const listeners = new Set();
  let micOn = false;
  let mediaCountsPending = false;
  let photoWaiter = null;
  const st = {}; // mirror of what we told the app

  function setStatus(o) { Object.assign(st, o); native.status(o); }

  let lock = Promise.resolve();
  function serial(fn) {
    const run = lock.then(fn, fn);
    lock = run.catch(() => {});
    return run;
  }

  async function send(command, payload, singleFrame) {
    payload = payload || [];
    let size = packetSize;
    if (singleFrame) size = Math.max(size, Math.min(maxWrite, 260, payload.length + HEADER));
    const frames = encode(command, payload, size);
    const reliable = frames.length > 1;
    for (const f of frames) await native.write(f, reliable);
  }

  function waitFrame(timeoutMs, label, match, start) {
    return new Promise((resolve, reject) => {
      const w = { match, resolve, reject };
      w.timer = setTimeout(() => { waiters = waiters.filter((x) => x !== w); reject(new Error('超时：' + label)); }, timeoutMs);
      waiters.push(w);
      if (start) Promise.resolve().then(start).catch((e) => { clearTimeout(w.timer); waiters = waiters.filter((x) => x !== w); reject(e); });
    });
  }

  function request(command, payload, opts) {
    opts = opts || {};
    const timeout = opts.timeout || native.settings().requestTimeout * 1000;
    return serial(() => waitFrame(timeout, hex(command), (f) => f.type === TYPE.response && f.command === command,
      () => send(command, payload, opts.singleFrame)));
  }

  function requireOK(f, label) {
    const s = status(f.payload);
    if (s !== 0) throw new Error(`${label} 失败（状态 ${s === null ? '空' : s}）`);
  }

  // ---- incoming ------------------------------------------------------------------------------
  function onData(bytes) {
    const frames = decoder.push(bytes);
    for (const f of frames) {
      if (micOn && f.command === CMD.aiRecordData && f.type === TYPE.notification) { native.mic(f.payload); continue; }
      handleFrame(f);
      for (const l of listeners) { try { l(f); } catch (e) { warn(String(e)); } }
      const i = waiters.findIndex((w) => w.match(f));
      if (i >= 0) { const w = waiters.splice(i, 1)[0]; clearTimeout(w.timer); w.resolve(f); }
    }
    if (decoder.malformed !== st.malformedFrames) setStatus({ malformedFrames: decoder.malformed });
  }

  function parseInfo(p) {
    const out = {};
    for (let i = 0; i + 2 <= p.length;) {
      const t = p[i], len = p[i + 1]; i += 2;
      if (i + len > p.length) break;
      out[t] = p.slice(i, i + len); i += len;
    }
    return out;
  }

  function applyInfo(info) {
    const o = {};
    if (info[INFO.battery] && info[INFO.battery].length) { const v = info[INFO.battery][0]; o.battery = Math.min(100, v & 0x7F); o.charging = (v & 0x80) !== 0; }
    if (info[INFO.firmware] && info[INFO.firmware].length === 4) o.firmware = info[INFO.firmware].slice().reverse().join('.');
    if (info[INFO.model]) o.model = str(info[INFO.model]);
    if (info[INFO.serial]) o.serial = str(info[INFO.serial]);
    if (info[INFO.videoLimit]) { const b = info[INFO.videoLimit]; o.videoLimit = b.length === 2 ? b[0] | (b[1] << 8) : b[0]; }
    if (info[INFO.wifiSupport] && info[INFO.wifiSupport].length) o.wifiSupportMask = info[INFO.wifiSupport][0];
    if (Object.keys(o).length) setStatus(o);
  }

  function handleFrame(f) {
    const n = f.type === TYPE.notification, p = f.payload;
    switch (f.command) {
      case INFO.battery: if (p.length) setStatus({ battery: Math.min(100, p[0] & 0x7F), charging: (p[0] & 0x80) !== 0 }); break;
      case CMD.workState: setStatus({ workState: status(p) }); break;
      case CMD.aiPicture: if (n) handlePhotoChunk(p); break;
      case CMD.cameraClose: if (n && status(p) === 0) setStatus({ videoRecording: false, audioRecording: false }); break;
      case CMD.wifiState: if (n) setStatus({ wifiState: status(p) }); break;
      case CMD.coprocessorVersion: if (n) { const s = str(p); if (s) setStatus({ coprocessor: s }); } break;
      case CMD.cameraCoprocessorInfo: if (n) setStatus({ cameraCoprocessorType: status(p) }); break;
      case CMD.storage: if (n && p.length === 8) setStatus({ storage: { used: u32(p, 0), free: u32(p, 4) } }); break;
      case CMD.mediaCounts:
        if (n) { mediaCountsPending = false; if (p.length === 12) setStatus({ counts: { images: u32(p, 0), videos: u32(p, 4), audio: u32(p, 8) } }); }
        break;
      case CMD.aiChatState:
        if (n && !micOn) { const m = status(p); if (m === 1 || m === 2) native.wake(m); }
        break;
    }
  }

  function handlePhotoChunk(p) {
    if (!p.length) return;
    const s = native.settings();
    if (photo.start === null) { photo.start = Date.now(); photo.chunks = 0; }
    photo.chunks++;
    const img = photo.append(p, s.strictPhotoEnd);
    const secs = (Date.now() - photo.start) / 1000;
    native.photoProgress({ bytes: photo.bytes.length, chunks: photo.chunks, seconds: secs, inProgress: !img });
    if (p[0] > 1) { setStatus({ lastError: `蓝牙照片失败（状态 ${p[0]}）` }); photo.start = null; }
    else if (photo.error) { setStatus({ lastError: '蓝牙照片不完整：' + photo.error }); photo.start = null; }
    if (img) {
      native.photoProgress({ bytes: img.length, chunks: photo.chunks, seconds: secs, inProgress: false });
      log(`蓝牙照片完成 ${img.length} 字节，${secs.toFixed(1)} 秒，${(img.length / 1024 / Math.max(secs, 0.001)).toFixed(1)} KB/s`);
      photo.start = null;
      native.photo(img);
      if (photoWaiter) { const w = photoWaiter; photoWaiter = null; w(img); }
    }
  }

  function findIp(p) {
    if (!p || p.length < 4) return null;
    let t = '';
    for (const b of p) t += (b >= 32 && b < 127) ? String.fromCharCode(b) : ' ';
    const m = t.match(/(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{2,5}))?/);
    if (m) return m[2] ? `${m[1]}:${m[2]}` : m[1];
    // 4 raw bytes (+2 port) after a status byte, e.g. [0, 192, 168, 4, 1, 0x90, 0x1F]
    if ((p.length === 5 || p.length === 7) && p[0] === 0 && (p[1] === 192 || p[1] === 172 || p[1] === 10)) {
      const ipb = `${p[1]}.${p[2]}.${p[3]}.${p[4]}`;
      return p.length === 7 ? `${ipb}:${p[5] | (p[6] << 8)}` : ipb;
    }
    return null;
  }

  // ---- commands ------------------------------------------------------------------------------
  async function requestInfo(types) {
    const q = [];
    for (const t of types) q.push(t & 255, 0);
    const f = await request(CMD.deviceInfo, q);
    const info = parseInfo(f.payload);
    applyInfo(info);
    return info;
  }

  function setTimePayload() {
    const now = new Date();
    const secs = Math.floor(now.getTime() / 1000) >>> 0;
    const off = (-now.getTimezoneOffset()) & 0xFFFF;
    return [secs & 255, (secs >> 8) & 255, (secs >> 16) & 255, (secs >>> 24) & 255, off & 255, off >> 8];
  }

  async function awaitPendingMediaCounts(timeoutMs) {
    if (!mediaCountsPending) return;
    try { await waitFrame(timeoutMs || 20000, '媒体数量', (f) => f.type === TYPE.notification && f.command === CMD.mediaCounts); } catch (e) {}
    mediaCountsPending = false;
  }

  async function refreshCounts() {
    requireOK(await request(CMD.storage), '读取存储');
    mediaCountsPending = true;
    try { requireOK(await request(CMD.mediaCounts), '读取媒体数量'); } catch (e) { mediaCountsPending = false; throw e; }
  }

  async function closeCamera() {
    for (let a = 0; a < CONFIG.closeCameraRetries; a++) {
      const s = status((await request(CMD.cameraClose)).payload);
      if (s === 0) { setStatus({ videoRecording: false, audioRecording: false }); return true; }
      if (s === 1) { if (a < CONFIG.closeCameraRetries - 1) await sleep(1000); continue; }
      if (s === 2) throw new Error('眼镜忙：正在传输媒体');
      if (s === 3) throw new Error('眼镜忙：正在升级');
      throw new Error(`关闭相机 失败（状态 ${s}）`);
    }
    throw new Error('眼镜忙：15 秒后仍在保存');
  }

  const steps = {
    async syncTime() { if (native.settings().syncTimeOnConnect) requireOK(await request(CMD.setTime, setTimePayload()), '同步时间'); },
    async workState() { setStatus({ workState: status((await request(CMD.workState)).payload) }); },
    async counts() { await refreshCounts(); },
    async cameraInfo() { setStatus({ cameraCoprocessorType: status((await request(CMD.cameraCoprocessorInfo)).payload) }); },
  };

  async function init() {
    decoder.reset(); photo.reset(); hostSeq = 0; waiters = []; micOn = false; mediaCountsPending = false;
    const s = native.settings();
    maxWrite = s.maxWrite || 20;
    packetSize = DEFAULT_PACKET;
    const [first, ...rest] = CONFIG.initQueries;
    const caps = await requestInfo(first);
    const reported = caps[INFO.maxPacket] && caps[INFO.maxPacket][0];
    if (reported > HEADER) packetSize = Math.min(reported, maxWrite, 260);
    if (s.packetOverride > HEADER) packetSize = Math.min(s.packetOverride, maxWrite, 260);
    setStatus({ packetSize: reported || DEFAULT_PACKET, negotiatedPacket: packetSize, maxWrite });
    log(`[脚本 ${VERSION}] 包长：眼镜 ${reported}，iOS ${maxWrite}，使用 ${packetSize}`);
    for (const q of rest) { try { await requestInfo(q); } catch (e) { warn('信息查询失败：' + e.message); } }
    for (const name of CONFIG.initSteps) { try { await steps[name](); } catch (e) { warn(name + '：' + e.message); } }
    log(`初始化完成：${st.model || '?'} 固件 ${st.firmware || '?'} 电量 ${st.battery == null ? '?' : st.battery}%`);
    return true;
  }

  async function capturePhoto() {
    const s = native.settings();
    await awaitPendingMediaCounts();
    for (let attempt = 1; ; attempt++) {
      photo.reset(); photo.start = Date.now(); photo.chunks = 0;
      native.photoProgress({ bytes: 0, chunks: 0, seconds: 0, inProgress: true });
      const started = Date.now();
      try {
        const done = new Promise((resolve, reject) => {
          photoWaiter = resolve;
          setTimeout(() => { if (photoWaiter === resolve) { photoWaiter = null; reject(new Error('超时：蓝牙照片')); } }, s.blePhotoTimeout * 1000);
        });
        // Status 1/2 = camera busy (previous photo/recording still open): close it and retry.
        let ok = false;
        for (let b = 0; b < 4 && !ok; b++) {
          const r = status((await request(CMD.cameraOn, [1])).payload);
          if (r === 0) { ok = true; break; }
          if (r === 3) throw new Error('眼镜正在升级');
          if (r === 4) throw new Error('眼镜电量低');
          warn(`E1 返回 ${r}（相机忙），关闭相机后重试 ${b + 1}`);
          try { await closeCamera(); } catch (e) { warn('关闭相机：' + e.message); }
          await sleep(800 + b * 700);
        }
        if (!ok) throw new Error('蓝牙拍照 失败：相机一直忙，重启眼镜试试');
        return await done;
      } catch (e) {
        photoWaiter = null;
        native.photoProgress({ bytes: 0, chunks: 0, seconds: 0, inProgress: false });
        if (s.blePhotoRetry && attempt === 1 && Date.now() - started < 8000) { warn('蓝牙照片失败（' + e.message + '），重试一次'); continue; }
        throw e;
      }
    }
  }

  // Wi-Fi config (E6) + file manager (E7); resolves with the media server address.
  async function openFileManager(o) {
    await awaitPendingMediaCounts();
    setStatus({ wifiState: null });
    let endpoint = null, wifiFailed = null, entered = false, dropped = false;
    const l = (f) => {
      // Any frame carrying an IPv4 address (E7, EC, F2 …) is taken as the media server.
      const ip = findIp(f.payload);
      if (ip && endpoint === null) { endpoint = ip; log(`地址来自 ${hex(f.command)}：${ip}`); }
      if (f.type !== TYPE.notification) return;
      if (f.command === CMD.fileManager && !ip) { const t = str(f.payload); if (t) endpoint = t; }
      if (f.command === CMD.wifiState) { const s = status(f.payload); if ([0, 4, 5].includes(s)) wifiFailed = s; }
      if (f.command === CMD.workState) {
        const s = status(f.payload);
        if (s === WORK.download) entered = true;
        if (s === WORK.connected && entered) dropped = true;
      }
    };
    listeners.add(l);
    try {
      const q = [0x01, 0x01, o.mode & 255];
      const ss = utf8(o.ssid || '').slice(0, 255), pw = utf8(o.password || '').slice(0, 255);
      const payload = q.concat([0x02, ss.length], ss, [0x03, pw.length], pw, [0x04, 0x01, (o.channel || 0) & 255]);
      let configured = false;
      for (let attempt = 1; attempt <= 3 && !configured; attempt++) {
        try {
          const single = CONFIG.singleFrameFirst ? attempt !== 2 : attempt === 2;
          const cfg = await request(CMD.configureWifi, payload, { timeout: attempt === 1 ? 6000 : 12000, singleFrame: single });
          requireOK(cfg, '配置眼镜 Wi-Fi');
          configured = true;
        } catch (e) {
          if (!String(e.message).startsWith('超时')) throw e;
          if (wifiFailed !== null) break;
          warn(`E6 无回应（第 ${attempt} 次，${attempt === 1 && CONFIG.singleFrameFirst ? '整包' : '分片'}）`);
        }
      }
      if (wifiFailed !== null) throw new Error(`眼镜 Wi-Fi 失败（状态 ${wifiFailed}）。检查热点名称/密码，并保持个人热点页面打开`);
      for (let attempt = 1; attempt <= CONFIG.fileManagerAttempts; attempt++) {
        entered = false; dropped = false;
        const s = status((await request(CMD.fileManager)).payload);
        if (s === 0) {
          const deadline = Date.now() + (o.timeout || 60) * 1000;
          while (endpoint === null && !dropped && wifiFailed === null && Date.now() < deadline) await sleep(100);
          if (wifiFailed !== null) throw new Error(`眼镜 Wi-Fi 失败（状态 ${wifiFailed}）`);
          if (dropped) { warn('眼镜放弃了下载会话，重试 ' + attempt); await sleep(500); continue; }
          if (!endpoint) throw new Error('超时：眼镜没有报告媒体服务器地址');
          return endpoint;
        }
        if (s === 1 || s === 3 || s === 5) { await sleep(500); continue; }
        if (s === 4) throw new Error('启动文件管理 失败（电量低）');
        throw new Error(`启动文件管理 失败（状态 ${s}）`);
      }
      throw new Error('眼镜忙：文件管理一直忙');
    } finally {
      listeners.delete(l);
    }
  }

  async function startRecording(cmd, field, label) {
    if (st[field]) { await closeCamera(); return false; }
    await awaitPendingMediaCounts();
    requireOK(await request(cmd), label);
    setStatus({ videoRecording: field === 'videoRecording', audioRecording: field === 'audioRecording' });
    return true;
  }

  globalThis.TuneBuds = {
    version: VERSION,
    config: CONFIG,
    onData,
    init,
    capturePhoto,
    async takeStoredPhoto() { await awaitPendingMediaCounts(); requireOK(await request(CMD.cameraOn, [0]), '拍照'); await sleep(2500); await closeCamera(); return true; },
    toggleVideo: () => startRecording(CMD.startVideo, 'videoRecording', '开始录像'),
    toggleAudio: () => startRecording(CMD.startAudio, 'audioRecording', '开始录音'),
    closeCamera,
    async closeAiChat() { await send(CMD.aiChatState, [0]); return true; },
    async openMic() { micOn = true; try { await request(CMD.aiChatState, [2], { timeout: 1500 }); } catch (e) {} return true; },
    async closeMic() { micOn = false; await send(CMD.aiChatState, [0]); return true; },
    async syncTime() { requireOK(await request(CMD.setTime, setTimePayload()), '同步时间'); return true; },
    async refreshCounts() { await refreshCounts(); return true; },
    async awaitPendingMediaCounts() { await awaitPendingMediaCounts(); return true; },
    async refreshAll() { await requestInfo([INFO.battery, INFO.firmware, INFO.model]); await requestInfo([INFO.serial, INFO.wifiSupport]); await refreshCounts(); return true; },
    async refreshBattery() { await requestInfo([INFO.battery]); return true; },
    openFileManager,
    // Raw access for experiments from web modules / remote tweaks.
    async raw(command, payload, singleFrame) { const f = await request(command, payload || [], { singleFrame }); return f.payload; },
  };
})();
