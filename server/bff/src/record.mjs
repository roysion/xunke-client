// 服务端录制 + 录制期间实时转写（准实时）。
//
// 视频：ffmpeg -c copy 落 mp4（零转码）
// 音频：并行拉一条 16k 单声道 PCM，每 60 秒切片送讯飞转写，每 5 片跑一次量表评分
//
// 这样客户端只需轮询 /record/live 就能看到"边录边出字幕 + 阶段评分"。

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

import { transcribeFile, pcmToWav } from "./iflytek.mjs";
import { compositeFilter, audioFilter, CANVAS_W, CANVAS_H } from "./ffmpeg_lib.mjs";
import { scoreLesson } from "./analysis.mjs";

const DIR = process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records");
const CHUNK_SECONDS = Number(process.env.RECORD_CHUNK_SECONDS || 60);
const SCORE_EVERY = Number(process.env.RECORD_SCORE_EVERY || 5);

const jobs = new Map();

function ensureDir() {
  fs.mkdirSync(DIR, { recursive: true });
}

/** 把任务元数据写成 sidecar，服务重启后仍能查转写与打点。 */
function persist(job) {
  try {
    const meta = {
      id: job.id,
      name: job.name,
      status: job.status,
      startedAt: job.startedAt,
      stoppedAt: job.stoppedAt,
      marks: job.marks,
      segments: job.segments,
      scores: job.scores,
      owner: job.owner,
      tracks: (job.tracks || []).map((t) => ({ no: t.no, label: t.label, status: t.status, file: t.file })),
    };
    fs.writeFileSync(`${job.file}.json`, JSON.stringify(meta), "utf8");
  } catch {}
}

/** 启动时从 sidecar 恢复历史任务（不含进行中的进程）。 */
export function loadPersistedRecords() {
  ensureDir();
  let n = 0;
  for (const f of fs.readdirSync(DIR)) {
    if (!f.endsWith(".mp4.json")) continue;
    try {
      const meta = JSON.parse(fs.readFileSync(path.join(DIR, f), "utf8"));
      if (!meta.id || jobs.has(meta.id)) continue;
      jobs.set(meta.id, {
        ...meta,
        file: path.join(DIR, f.replace(/\.json$/, "")),
        status: meta.status === "recording" ? "interrupted" : meta.status,
        segments: meta.segments || [],
        marks: meta.marks || [],
        scores: meta.scores || [],
        chunks: Math.ceil((meta.segments || []).length / 3),
        tracks: (meta.tracks || []).map((t) => ({ ...t, status: t.status === "recording" ? "interrupted" : t.status })),
      });
      n += 1;
    } catch {}
  }
  return n;
}

function wavHeader(pcmLength) {
  const h = Buffer.alloc(44);
  h.write("RIFF", 0);
  h.writeUInt32LE(36 + pcmLength, 4);
  h.write("WAVE", 8);
  h.write("fmt ", 12);
  h.writeUInt32LE(16, 16);
  h.writeUInt16LE(1, 20);
  h.writeUInt16LE(1, 22);
  h.writeUInt32LE(16000, 24);
  h.writeUInt32LE(32000, 28);
  h.writeUInt16LE(2, 32);
  h.writeUInt16LE(16, 34);
  h.write("data", 36);
  h.writeUInt32LE(pcmLength, 40);
  return h;
}

/**
 * 自动清理：只在磁盘剩余空间低于阈值时删旧录制。
 *
 * 环境变量：
 *   RECORD_MIN_FREE_GB    低于该值触发清理（默认 20）
 *   RECORD_TARGET_FREE_GB 清理到此值以上停止（默认 35）
 *   RECORD_KEEP_HOURS     最近多少小时内的录制不删（默认 12）
 *
 * 策略：按时间从旧到新删，每个任务连同 .json/.pcm/多路文件一起删。
 */
export function cleanupRecords() {
  ensureDir();
  const minFreeGb = Number(process.env.RECORD_MIN_FREE_GB ?? 20);
  const targetGb = Number(process.env.RECORD_TARGET_FREE_GB ?? 35);
  const keepHours = Number(process.env.RECORD_KEEP_HOURS ?? 12);

  const free = freeBytes(DIR);
  if (free === null) return { skipped: "无法读取磁盘信息" };
  const freeGb = free / 1024 ** 3;
  if (freeGb >= minFreeGb) {
    return { freed: 0, freeGb: Math.round(freeGb * 10) / 10, reason: "剩余空间充足，未清理" };
  }

  // 按 id 归组，避免把同一任务的多路文件删一半
  const groups = new Map(); // id -> {files:[], bytes, mtime}
  for (const name of fs.readdirSync(DIR)) {
    const m = /^(rec_\d+)/.exec(name);
    const id = m ? m[1] : name;
    const p = path.join(DIR, name);
    let st;
    try {
      st = fs.statSync(p);
    } catch {
      continue;
    }
    if (!st.isFile()) continue;
    const g = groups.get(id) || { files: [], bytes: 0, mtime: 0 };
    g.files.push(p);
    g.bytes += st.size;
    g.mtime = Math.max(g.mtime, st.mtimeMs);
    groups.set(id, g);
  }

  const cutoff = Date.now() - keepHours * 3600_000;
  const ordered = [...groups.entries()]
    .filter(([, g]) => g.mtime < cutoff) // 太新的不动
    .sort((a, b) => a[1].mtime - b[1].mtime);

  const removed = [];
  let currentFree = free;
  for (const [id, g] of ordered) {
    if (currentFree / 1024 ** 3 >= targetGb) break;
    let freed = 0;
    for (const f of g.files) {
      try {
        const size = fs.statSync(f).size;
        fs.unlinkSync(f);
        freed += size;
      } catch {}
    }
    jobs.delete(id);
    currentFree += freed;
    removed.push(id);
  }

  return {
    removed: removed.length,
    removedIds: removed.slice(0, 20),
    freeGbBefore: Math.round(freeGb * 10) / 10,
    freeGbAfter: Math.round((currentFree / 1024 ** 3) * 10) / 10,
    policy: { minFreeGb, targetGb, keepHours },
  };
}

/** 读取某目录所在文件系统的剩余字节数 */
function freeBytes(dir) {
  try {
    const st = fs.statfsSync(dir);
    return Number(st.bavail) * Number(st.bsize);
  } catch {
    return null;
  }
}

/** 录盘状态（给 /status 用） */
export function recordStorage() {
  const free = freeBytes(DIR);
  return {
    dir: DIR,
    freeGb: free === null ? null : Math.round((free / 1024 ** 3) * 10) / 10,
    minFreeGb: Number(process.env.RECORD_MIN_FREE_GB ?? 20),
    targetGb: Number(process.env.RECORD_TARGET_FREE_GB ?? 35),
    keepHours: Number(process.env.RECORD_KEEP_HOURS ?? 12),
  };
}

export function listRecords() {
  ensureDir();
  return [...jobs.values()].map((j) => ({
    id: j.id,
    name: j.name,
    status: j.status,
    startedAt: j.startedAt,
    stoppedAt: j.stoppedAt,
    bytes: (j.tracks && j.tracks.length
      ? j.tracks.reduce((a, t) => a + (fs.existsSync(t.file) ? fs.statSync(t.file).size : 0), 0)
      : (fs.existsSync(j.file) ? fs.statSync(j.file).size : 0)),
    tracks: (j.tracks || []).map((t) => ({
      no: t.no,
      label: t.label,
      status: t.status,
      file: path.basename(t.file),
      bytes: fs.existsSync(t.file) ? fs.statSync(t.file).size : 0,
    })),
    chunks: j.chunks,
    marks: j.marks.length,
    owner: j.owner,
    error: j.error,
  }));
}

/** 录制中的课堂事件打点（提问/讨论/演示…）。 */
export function markRecord(id, label) {
  const j = jobs.get(id);
  if (!j) return { ok: false, message: "任务不存在" };
  const at = Math.max(0, Math.round((Date.now() - j.startedAt) / 1000));
  j.marks.push({ at, label });
  persist(j);
  return { ok: true, at };
}

export function liveState(id) {
  const j = jobs.get(id);
  if (!j) return null;
  return {
    id: j.id,
    status: j.status,
    startedAt: j.startedAt,
    chunks: j.chunks,
    marks: j.marks,
    segments: j.segments.slice(-40),
    scores: j.scores.slice(-5),
    asrError: j.asrError,
  };
}

function startAudioPipeline(job, url) {
  const pcmPath = `${job.file}.pcm`;
  const audioProc = spawn(
    "ffmpeg",
    ["-hide_banner", "-loglevel", "error", "-i", url, "-vn", "-ac", "1", "-ar", "16000", "-f", "s16le", "-y", pcmPath],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  job.audioProc = audioProc;
  job.pcmPath = pcmPath;
  audioProc.stderr.on("data", (d) => {
    const t = d.toString();
    // 只记录真正的错误，忽略 dts/past duration 之类的告警
    if (/error|failed|Invalid data/i.test(t)) job.asrError = t.slice(0, 200);
  });

  let offset = 0;
  let transcoding = false;
  job.timer = setInterval(async () => {
    if (transcoding || !fs.existsSync(pcmPath)) return;
    transcoding = true;
    try {
      const size = fs.statSync(pcmPath).size;
      const chunkBytes = CHUNK_SECONDS * 32000;
      if (size - offset < chunkBytes) {
        transcoding = false;
        return;
      }
      const fd = fs.openSync(pcmPath, "r");
      const buf = Buffer.alloc(chunkBytes);
      fs.readSync(fd, buf, 0, chunkBytes, offset);
      fs.closeSync(fd);
      const base = Math.round((offset / 32000) * 1000);
      offset += chunkBytes;

      const appId = process.env.IFLYTEK_APPID;
      const apiKey = process.env.IFLYTEK_APIKEY;
      const apiSecret = process.env.IFLYTEK_APISECRET;
      if (!appId || !apiKey || !apiSecret) {
        job.asrError = "未配置讯飞密钥，跳过转写";
        transcoding = false;
        return;
      }
      const segs = await transcribeFile({
        buffer: Buffer.concat([wavHeader(buf.length), buf]),
        fileName: "chunk.wav",
        appId, apiKey, apiSecret,
        durationMs: CHUNK_SECONDS * 1000,
      });
      for (const s of segs) {
        job.segments.push({ start_ms: s.start_ms + base, end_ms: s.end_ms + base, text: s.text });
      }
      job.chunks += 1;
      job.asrError = null;
      persist(job);

      if (job.chunks % SCORE_EVERY === 0 && process.env.DEEPSEEK_KEY) {
        try {
          const report = await scoreLesson(
            { meta: { durationMs: offset / 32 }, segments: job.segments },
            process.env.DEEPSEEK_KEY,
          );
          job.scores.push({
            at: Math.round(offset / 32000),
            total: report.total,
            coverage: report.coverage,
            level: report.level?.label ?? null,
            dimensions: (report.dimensions || []).map((d) => ({
              name: d.name,
              score: d.score,
              note: (d.rationale || d.summary || "").slice(0, 80),
            })),
          });
        } catch (e) {
          job.asrError = `评分失败: ${String(e.message || e).slice(0, 120)}`;
        }
      }
    } catch (e) {
      job.asrError = String(e.message || e).slice(0, 200);
    } finally {
      transcoding = false;
    }
  }, 15000);
}

export function startRecord({ url, urls, name, maxSeconds = 6 * 3600, owner = null }) {
  ensureDir();
  if (owner) {
    const mine = [...jobs.values()].filter((j) => j.owner === owner && j.status === "recording").length;
    if (mine >= 2) throw new Error("同一会话最多同时 2 路录制");
  }
  const id = `rec_${Date.now()}`;
  const safe = String(name || "record").replace(/[^\w\u4e00-\u9fa5-]+/g, "_").slice(0, 40);
  const file = path.join(DIR, `${id}_${safe}.mp4`);

  // 支持一次录多路（教师/学生/电脑）。单路时保持原行为。
  const list = Array.isArray(urls) && urls.length
    ? urls
    : [{ no: 12, label: "", url }];

  // 多路：合成一个画面（左大右二），而不是分别录三个文件
  if (list.length > 1) {
    const args = ["-hide_banner", "-loglevel", "warning", "-fflags", "+genpts"];
    for (const t of list) args.push("-i", t.url);
    // 注意：-t 必须放输出侧。放输入侧只限制第一路，其余输入会跑完整段，导致一直编码不结束。
    const vf = compositeFilter(list.length);
    // 人声：教师(12)优先作为主音轨，电脑(20)始终混入
    const humanIdx = list.findIndex((t) => t.no === 12);
    const pcIdx = list.findIndex((t) => t.no === 20);
    // 默认只录人声。电脑音频是教室扬声器的声音，麦克风会二次拾取，
    // 两路一起录会产生明显回音（实测），需要时用 RECORD_MIX_PC=1 打开。
    const audioIdx = [humanIdx >= 0 ? humanIdx : 0];
    if (process.env.RECORD_MIX_PC === "1" && pcIdx >= 0 && pcIdx !== audioIdx[0]) {
      audioIdx.push(pcIdx);
    }
    const af = audioFilter(audioIdx);
    const filters = [vf.filter, af?.filter].filter(Boolean).join(";");
    args.push("-filter_complex", filters, "-map", `[${vf.out}]`);
    if (af) args.push("-map", `[${af.out}]`, "-c:a", "aac", "-b:a", "96k");
    args.push("-t", String(maxSeconds),
      "-avoid_negative_ts", "make_zero",
      "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
      "-s", `${CANVAS_W}x${CANVAS_H}`, "-movflags", "+faststart", "-y", file);

    const proc = spawn("ffmpeg", args, { stdio: ["ignore", "ignore", "pipe"] });
    const job = {
      id, name: name || safe, file, startedAt: Date.now(),
      status: "recording", error: null, chunks: 0, segments: [], scores: [], marks: [], owner,
      tracks: [], composite: true,
    };
    jobs.set(id, job);
    proc.stderr.on("data", (d) => {
      const t = d.toString();
      if (/error|failed/i.test(t)) job.error = t.slice(0, 300);
    });
    proc.on("exit", (code, signal) => {
      // 主动停止时 ffmpeg 会被 SIGINT 结束，这属于正常收尾
      const okEnd = code === 0 || signal === "SIGINT" || signal === "SIGTERM" || job.stopRequested;
      job.status = okEnd ? "done" : "failed";
      job.stoppedAt = Date.now();
      if (!okEnd && !job.error) job.error = `ffmpeg exit ${code ?? signal}`;
      try { job.audioProc?.kill("SIGINT"); } catch {}
      clearInterval(job.timer);
      persist(job);
    });
    job.proc = proc;
    startAudioPipeline(job, list[humanIdx >= 0 ? humanIdx : 0].url);
    return { id, file, name: job.name, composite: true };
  }

  const tracks = list.map((t, idx) => {
    const suffix = list.length > 1 ? `_${t.label || t.no}` : "";
    const trackFile = list.length > 1 ? file.replace(/\.mp4$/, `${suffix}.mp4`) : file;
    const proc = spawn(
      "ffmpeg",
      ["-hide_banner", "-loglevel", "warning", "-t", String(maxSeconds), "-i", t.url,
       "-c", "copy", "-movflags", "+faststart", "-y", trackFile],
      { stdio: ["ignore", "ignore", "pipe"] },
    );
    const track = { no: t.no, label: t.label || "", url: t.url, file: trackFile, proc, status: "recording", error: null };
    proc.stderr.on("data", (d) => {
      const text = d.toString();
      if (/error|failed/i.test(text)) track.error = text.slice(0, 200);
    });
    proc.on("exit", (code, signal) => {
      const okEnd = code === 0 || signal === "SIGINT" || signal === "SIGTERM" || job.stopRequested;
      track.status = okEnd ? "done" : "failed";
      if (!okEnd && !track.error) track.error = `ffmpeg exit ${code ?? signal}`;
      if (job.tracks.every((x) => x.status !== "recording")) {
        job.status = job.tracks.some((x) => x.status === "failed") ? "failed" : "done";
        job.stoppedAt = Date.now();
        persist(job);
      }
    });
    return track;
  });

  const job = {
    id, name: name || safe, file, startedAt: Date.now(),
    status: "recording", error: null, chunks: 0, segments: [], scores: [], marks: [], owner,
    tracks,
  };
  jobs.set(id, job);

  // 音频优先取教师路（实测远场识别率最好的是主讲）
  const audioSource = (tracks.find((x) => x.no === 12) || tracks[0]).url;
  startAudioPipeline(job, audioSource);
  return { id, file, name: job.name, tracks: tracks.map((t) => ({ no: t.no, label: t.label, file: t.file })) };
}

export function recordDetail(id) {
  const j = jobs.get(id);
  if (!j) {
    // 任务已不在内存（如服务重启）：退回磁盘信息
    return null;
  }
  return {
    id: j.id,
    name: j.name,
    status: j.status,
    startedAt: j.startedAt,
    stoppedAt: j.stoppedAt,
    marks: j.marks,
    segments: j.segments,
    scores: j.scores,
    owner: j.owner,
    file: j.file ? path.basename(j.file) : null,
    tracks: (j.tracks || []).map((t) => ({ no: t.no, label: t.label, status: t.status, file: path.basename(t.file) })),
  };
}

export function deleteRecord(id, owner = null) {
  const j = jobs.get(id);
  const target = j ? j.file : null;
  if (j && (j.status === "recording" || j.status === "stopping")) {
    for (const t of j.tracks || []) {
      try { t.proc.kill("SIGKILL"); } catch {}
    }
    try { j.proc?.kill("SIGKILL"); } catch {}
    try { j.audioProc?.kill("SIGKILL"); } catch {}
    clearInterval(j.timer);
  }
  // 不依赖内存里的路径：按 id 前缀扫描目录，删掉所有关联文件（mp4/pcm/json/多路后缀）
  let removed = 0;
  try {
    for (const f of fs.readdirSync(DIR)) {
      if (!f.startsWith(`${id}_`) && !f.startsWith(`${id}.`)) continue;
      try {
        fs.unlinkSync(path.join(DIR, f));
        removed += 1;
      } catch {}
    }
  } catch {}
  if (j) jobs.delete(id);
  return { ok: removed > 0, removed };
}

export function stopRecord(id, owner = null) {
  const job = jobs.get(id);
  if (!job) return { ok: false, message: "任务不存在" };
  if (owner && job.owner && job.owner !== owner) {
    return { ok: false, message: "不是本人发起的录制" };
  }
  if (job.status === "recording" || job.status === "stopping") {
    // 合成录制用 job.proc（tracks 为空），必须一起杀，否则永远卡在 stopping
    for (const t of job.tracks || []) {
      try { t.proc.kill("SIGINT"); } catch {}
    }
    try { job.proc?.kill("SIGINT"); } catch {}
    try { job.audioProc?.kill("SIGINT"); } catch {}
    job.status = "stopping";
    job.stopRequested = true; // 主动停止：退出码非 0 也算正常
    clearInterval(job.timer);

    // 看门狗：15 秒还没退出就强制结束，避免文件一直不封口
    setTimeout(() => {
      const j = jobs.get(id);
      if (!j || j.status !== "stopping") return;
      try { j.proc?.kill("SIGKILL"); } catch {}
      for (const t of j.tracks || []) {
        try { t.proc.kill("SIGKILL"); } catch {}
      }
      j.status = "done";
      j.stoppedAt = Date.now();
      persist(j);
    }, 15000).unref?.();
  }
  return { ok: true };
}
