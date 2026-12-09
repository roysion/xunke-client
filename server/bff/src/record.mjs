// 服务端录制：拉流 → ffmpeg -c copy 落盘，零转码。
//
// 为什么放服务端：手机端录制受后台/锁屏限制，且平台流地址带 ticket；
// 服务端常驻进程录制最稳，客户端只负责下发指令与查看进度。

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const DIR = process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records");
const jobs = new Map(); // id -> {id, name, file, startedAt, proc, status, error}

function ensureDir() {
  fs.mkdirSync(DIR, { recursive: true });
}

export function listRecords() {
  ensureDir();
  return [...jobs.values()].map((j) => ({
    id: j.id,
    name: j.name,
    status: j.status,
    startedAt: j.startedAt,
    stoppedAt: j.stoppedAt,
    bytes: fs.existsSync(j.file) ? fs.statSync(j.file).size : 0,
    error: j.error,
  }));
}

export function startRecord({ url, name, maxSeconds = 3600 }) {
  ensureDir();
  const id = `rec_${Date.now()}`;
  const safe = String(name || "record").replace(/[^\w\u4e00-\u9fa5-]+/g, "_").slice(0, 40);
  const file = path.join(DIR, `${id}_${safe}.mp4`);

  const args = [
    "-hide_banner", "-loglevel", "warning",
    "-t", String(maxSeconds),
    "-i", url,
    "-c", "copy",
    "-movflags", "+faststart",
    "-y", file,
  ];
  const proc = spawn("ffmpeg", args, { stdio: ["ignore", "ignore", "pipe"] });
  const job = { id, name: name || safe, file, startedAt: Date.now(), proc, status: "recording", error: null };
  jobs.set(id, job);

  proc.stderr.on("data", (d) => {
    const t = d.toString();
    if (/error|failed/i.test(t)) job.error = t.slice(0, 300);
  });
  proc.on("exit", (code) => {
    job.status = code === 0 ? "done" : "failed";
    job.stoppedAt = Date.now();
    if (code !== 0 && !job.error) job.error = `ffmpeg exit ${code}`;
  });

  return { id, file, name: job.name };
}

export function stopRecord(id) {
  const job = jobs.get(id);
  if (!job) return { ok: false, message: "任务不存在" };
  if (job.status === "recording") {
    job.proc.kill("SIGINT"); // ffmpeg 收到 SIGINT 会正常收尾 moov
    job.status = "stopping";
  }
  return { ok: true };
}
