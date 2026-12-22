// Converte un MP4 VP9/AV1 in un MP4 H.264 (solo video) con WebCodecs, dentro una WKWebView nascosta.
// iOS non offre un decoder VP9 alle app, ma WebKit sì. L'audio lo riunisce poi VideoMerger.
"use strict";
(() => {
  const CONTAINERS = new Set(["moov", "trak", "mdia", "minf", "stbl", "mvex", "moof", "traf"]);
  let input = [], output = null;

  // ---------------------------------------------------------------- lettura MP4
  function boxes(dv, start, end) {
    const list = [];
    for (let p = start; p + 8 <= end;) {
      let size = dv.getUint32(p), head = 8;
      const type = String.fromCharCode(dv.getUint8(p + 4), dv.getUint8(p + 5), dv.getUint8(p + 6), dv.getUint8(p + 7));
      if (size === 1) { size = Number(dv.getBigUint64(p + 8)); head = 16; } else if (size === 0) size = end - p;
      if (size < head) break;
      const b = { type, start: p, body: p + head, end: Math.min(p + size, end) };
      if (CONTAINERS.has(type)) b.kids = boxes(dv, b.body, b.end);
      list.push(b);
      p += size;
    }
    return list;
  }
  const find = (b, path) => path.split("/").reduce((x, t) => x && (x.kids || []).find((k) => k.type === t), b);

  function codecString(dv, entry) {
    const type = String.fromCharCode(...new Uint8Array(dv.buffer, entry + 4, 4));
    const end = entry + dv.getUint32(entry);
    const conf = boxes(dv, entry + 86, end).find((b) => b.type === "vpcC" || b.type === "av1C");
    const two = (n) => String(n).padStart(2, "0");
    if (type === "vp09") {
      if (!conf) return "vp09.00.41.08";
      const b = conf.body + 4;
      return `vp09.${two(dv.getUint8(b))}.${two(dv.getUint8(b + 1) || 41)}.${two(dv.getUint8(b + 2) >> 4)}`;
    }
    if (type === "av01" && conf) {
      const a = dv.getUint8(conf.body + 1), c = dv.getUint8(conf.body + 2);
      return `av01.${a >> 5}.${two(a & 31)}${c & 128 ? "H" : "M"}.${c & 64 ? "10" : "08"}`;
    }
    throw new Error(`codec ${type} non convertibile`);
  }

  function demux(buf) {
    const dv = new DataView(buf), u32 = (p) => dv.getUint32(p);
    const top = boxes(dv, 0, buf.byteLength), moov = top.find((b) => b.type === "moov");
    if (!moov) throw new Error("MP4 non valido");
    const trak = moov.kids.find((t) => {
      const h = t.type === "trak" && find(t, "mdia/hdlr");
      return h && u32(h.body + 8) === 0x76696465; // "vide"
    });
    if (!trak) throw new Error("traccia video mancante");
    const tkhd = find(trak, "tkhd"), mdhd = find(trak, "mdia/mdhd"), stbl = find(trak, "mdia/minf/stbl");
    const long = dv.getUint8(tkhd.body) === 1;
    const id = u32(tkhd.body + (long ? 20 : 12));
    const matrix = new Uint8Array(buf.slice(tkhd.body + (long ? 52 : 40), tkhd.body + (long ? 88 : 76)));
    const scale = u32(mdhd.body + (dv.getUint8(mdhd.body) === 1 ? 20 : 12));
    const entry = find(stbl, "stsd").body + 8;
    const track = {
      codec: codecString(dv, entry), width: dv.getUint16(entry + 32), height: dv.getUint16(entry + 34),
      matrix, samples: [],
    };
    const add = (offset, size, ticks, dur, key) =>
      track.samples.push({ offset, size, key, t: Math.round(ticks * 1e6 / scale), d: Math.round(dur * 1e6 / scale) });

    // file normale: tabelle in stbl
    const stsz = find(stbl, "stsz"), count = stsz ? u32(stsz.body + 8) : 0;
    if (count) {
      const fixed = u32(stsz.body + 4), stsc = find(stbl, "stsc"), stts = find(stbl, "stts"), stss = find(stbl, "stss");
      const co = find(stbl, "stco") || find(stbl, "co64"), wide = co.type === "co64";
      const keys = stss && new Set(Array.from({ length: u32(stss.body + 4) }, (_, i) => u32(stss.body + 8 + i * 4)));
      const durs = [];
      for (let i = 0; i < u32(stts.body + 4); i++) {
        for (let n = u32(stts.body + 8 + i * 8); n > 0 && durs.length < count; n--) durs.push(u32(stts.body + 12 + i * 8));
      }
      let n = 0, ticks = 0, run = 0;
      const runs = u32(stsc.body + 4);
      for (let c = 0; c < u32(co.body + 4) && n < count; c++) {
        while (run + 1 < runs && u32(stsc.body + 8 + (run + 1) * 12) <= c + 1) run++;
        let off = wide ? Number(dv.getBigUint64(co.body + 8 + c * 8)) : u32(co.body + 8 + c * 4);
        for (let k = u32(stsc.body + 12 + run * 12); k > 0 && n < count; k--, n++) {
          const size = fixed || u32(stsz.body + 12 + n * 4), dur = durs[n] || 0;
          add(off, size, ticks, dur, !keys || keys.has(n + 1));
          off += size;
          ticks += dur;
        }
      }
      return track;
    }

    // file a frammenti (DASH): moof/traf/trun
    const trex = ((find(moov, "mvex") || {}).kids || []).find((b) => b.type === "trex" && u32(b.body + 4) === id);
    const base = trex ? { dur: u32(trex.body + 12), size: u32(trex.body + 16), flags: u32(trex.body + 20) } : { dur: 0, size: 0, flags: 0 };
    let ticks = 0;
    for (const moof of top.filter((b) => b.type === "moof")) {
      for (const traf of moof.kids.filter((b) => b.type === "traf")) {
        const tfhd = find(traf, "tfhd"), tf = u32(tfhd.body) & 0xffffff;
        if (u32(tfhd.body + 4) !== id) continue;
        const def = { ...base };
        let p = tfhd.body + 8, origin = moof.start;
        if (tf & 1) { origin = Number(dv.getBigUint64(p)); p += 8; }
        if (tf & 2) p += 4;
        if (tf & 8) { def.dur = u32(p); p += 4; }
        if (tf & 16) { def.size = u32(p); p += 4; }
        if (tf & 32) { def.flags = u32(p); p += 4; }
        const tfdt = find(traf, "tfdt");
        if (tfdt) ticks = dv.getUint8(tfdt.body) === 1 ? Number(dv.getBigUint64(tfdt.body + 4)) : u32(tfdt.body + 4);
        let off = origin;
        for (const trun of traf.kids.filter((b) => b.type === "trun")) {
          const fl = u32(trun.body) & 0xffffff, n = u32(trun.body + 4);
          let q = trun.body + 8, first = null;
          if (fl & 1) { off = origin + dv.getInt32(q); q += 4; }
          if (fl & 4) { first = u32(q); q += 4; }
          for (let i = 0; i < n; i++) {
            let { dur, size, flags } = def;
            if (fl & 0x100) { dur = u32(q); q += 4; }
            if (fl & 0x200) { size = u32(q); q += 4; }
            if (fl & 0x400) { flags = u32(q); q += 4; } else if (i === 0 && first !== null) flags = first;
            if (fl & 0x800) q += 4;
            add(off, size, ticks, dur, !(flags & 0x10000));
            off += size;
            ticks += dur;
          }
        }
      }
    }
    return track;
  }

  // ---------------------------------------------------------------- scrittura MP4
  const bytes = (...parts) => {
    const list = parts.map((x) => (typeof x === "string" ? Uint8Array.from(x, (c) => c.charCodeAt(0)) : x instanceof Uint8Array ? x : Uint8Array.from(x)));
    const out = new Uint8Array(list.reduce((n, x) => n + x.length, 0));
    let p = 0;
    for (const x of list) { out.set(x, p); p += x.length; }
    return out;
  };
  const n32 = (...v) => { const d = new DataView(new ArrayBuffer(v.length * 4)); v.forEach((x, i) => d.setUint32(i * 4, x)); return new Uint8Array(d.buffer); };
  const n16 = (...v) => bytes(v.flatMap((x) => [(x >> 8) & 255, x & 255]));
  const box = (type, ...parts) => { const b = bytes(...parts); return bytes(n32(b.length + 8), type, b); };

  function mux(chunks, avcC, w, h, matrix, tail) {
    const TS = 90000, tick = (us) => Math.round(us * TS / 1e6);
    const origin = Math.min(...chunks.map((c) => c.t));
    const pts = chunks.map((c) => tick(c.t - origin));
    const dts = [...pts].sort((a, b) => a - b); // con i B-frame l'ordine di decodifica è diverso da quello mostrato
    const durs = dts.map((t, i) => Math.max(1, i + 1 < dts.length ? dts[i + 1] - t : tick(tail)));
    const total = durs.reduce((a, b) => a + b, 0), ms = Math.round(total / TS * 1000);
    const cts = pts.map((t, i) => t - dts[i]);
    const keys = chunks.flatMap((c, i) => (c.key ? [i + 1] : []));
    const plain = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000];
    const size = chunks.reduce((n, c) => n + c.data.length, 0);
    const ftyp = box("ftyp", "isom", n32(512), "isomiso2avc1mp41");
    const avc1 = box("avc1", n32(0), n16(0, 1), n32(0, 0, 0, 0), n16(w, h), n32(0x480000, 0x480000, 0), n16(1),
      new Uint8Array(32), n16(24, 0xffff), box("avcC", avcC));
    const moov = (offset) => box("moov",
      box("mvhd", n32(0, 0, 0, 1000, ms, 0x10000), n16(0x100, 0), n32(0, 0, ...plain, 0, 0, 0, 0, 0, 0, 2)),
      box("trak",
        box("tkhd", n32(3, 0, 0, 1, 0, ms, 0, 0, 0, 0), matrix, n32(w * 65536, h * 65536)),
        box("mdia",
          box("mdhd", n32(0, 0, 0, TS, total), n16(0x55c4, 0)),
          box("hdlr", n32(0, 0), "vide", n32(0, 0, 0), "VideoHandler\0"),
          box("minf",
            box("vmhd", n32(1, 0, 0)),
            box("dinf", box("dref", n32(0, 1), box("url ", n32(1)))),
            box("stbl",
              box("stsd", n32(0, 1), avc1),
              box("stts", n32(0, durs.length, ...durs.flatMap((d) => [1, d]))),
              cts.some((x) => x) ? box("ctts", n32(0x1000000, cts.length, ...cts.flatMap((x) => [1, x]))) : [],
              box("stss", n32(0, keys.length, ...keys)),
              box("stsc", n32(0, 1, 1, chunks.length, 1)),
              box("stsz", n32(0, 0, chunks.length, ...chunks.map((c) => c.data.length))),
              box("stco", n32(0, 1, offset)))))));
    const head = ftyp.length + moov(0).length + 8;
    return bytes(ftyp, moov(head), n32(size + 8), "mdat", ...chunks.map((c) => c.data));
  }

  // ---------------------------------------------------------------- conversione
  async function convert(onProgress) {
    if (typeof VideoDecoder === "undefined" || typeof VideoEncoder === "undefined") throw new Error("WebCodecs non disponibile");
    const buf = await new Blob(input).arrayBuffer();
    input = [];
    const track = demux(buf), { samples } = track;
    if (!samples.length) throw new Error("nessun fotogramma");
    const last = samples[samples.length - 1];
    const seconds = (last.t + last.d - samples[0].t) / 1e6 || 1;
    const fps = Math.min(60, Math.max(1, samples.length / seconds));
    const width = track.width & ~1, height = track.height & ~1;
    const decConfig = { codec: track.codec, codedWidth: track.width, codedHeight: track.height };
    if (!(await VideoDecoder.isConfigSupported(decConfig)).supported) throw new Error(`${track.codec} non supportato`);
    const bitrate = Math.round(Math.min(14e6, Math.max(2e6, width * height * fps * 0.15)));
    let encConfig = null;
    for (const codec of ["avc1.640028", "avc1.64002a", "avc1.640033", "avc1.4d0028", "avc1.42e028"]) {
      const c = { codec, width, height, bitrate, framerate: Math.round(fps), avc: { format: "avc" } };
      try { if ((await VideoEncoder.isConfigSupported(c)).supported) { encConfig = c; break; } } catch (_) { /* provo il prossimo */ }
    }
    if (!encConfig) throw new Error("codifica H.264 non supportata");

    const chunks = [];
    let avcC = null, failure = null, frames = 0, lastKey = -Infinity;
    const encoder = new VideoEncoder({
      output: (chunk, meta) => {
        const data = new Uint8Array(chunk.byteLength);
        chunk.copyTo(data);
        const d = meta && meta.decoderConfig && meta.decoderConfig.description;
        if (d && !avcC) avcC = ArrayBuffer.isView(d) ? new Uint8Array(d.buffer, d.byteOffset, d.byteLength).slice() : new Uint8Array(d.slice(0));
        chunks.push({ data, t: chunk.timestamp, key: chunk.type === "key" });
      },
      error: (e) => { failure = failure || e; },
    });
    encoder.configure(encConfig);
    const decoder = new VideoDecoder({
      output: (frame) => {
        try {
          const keyFrame = frame.timestamp - lastKey >= 2e6;
          if (keyFrame) lastKey = frame.timestamp;
          if (!failure) encoder.encode(frame, { keyFrame });
          frames++;
        } catch (e) { failure = failure || e; } finally { frame.close(); }
      },
      error: (e) => { failure = failure || e; },
    });
    decoder.configure(decConfig);
    try {
      for (let i = 0; i < samples.length && !failure; i++) {
        const s = samples[i];
        decoder.decode(new EncodedVideoChunk({
          type: s.key ? "key" : "delta", timestamp: s.t, duration: s.d, data: new Uint8Array(buf, s.offset, s.size),
        }));
        // non accumulo fotogrammi: a 1080p finirebbe la memoria
        while (!failure && (decoder.decodeQueueSize > 6 || encoder.encodeQueueSize > 6)) await new Promise((r) => setTimeout(r, 4));
        if (i % 15 === 0) onProgress(i / samples.length);
      }
      if (!failure) await decoder.flush();
      if (!failure) await encoder.flush();
    } catch (e) { failure = failure || e; }
    for (const c of [decoder, encoder]) if (c.state !== "closed") c.close();
    if (failure) throw failure;
    if (!chunks.length || !avcC) throw new Error("conversione vuota");
    if (chunks.length < frames * 0.9) throw new Error("fotogrammi persi nella conversione");
    output = mux(chunks, avcC, width, height, track.matrix, last.d || 1e6 / fps);
    return output.length;
  }

  // ---------------------------------------------------------------- scambio dati con Swift (base64 a blocchi)
  window.tessy = {
    push(b64) { input.push(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))); return true; },
    convert,
    read(offset, length) {
      const part = output.subarray(offset, offset + length);
      let s = "";
      for (let i = 0; i < part.length; i += 8192) s += String.fromCharCode.apply(null, part.subarray(i, i + 8192));
      return btoa(s);
    },
  };
})();
