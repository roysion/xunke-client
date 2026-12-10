// 教室信号质量探测：判断每路信号是否"正常"（能解码且画面非黑）。
//
// 判据：ffmpeg signalstats 的 YAVG（平均亮度）。
//   YAVG ≈ 16  → 纯黑（HDMI 未接 / 无信号）
//   YAVG >= 20 → 有画面
// 结果缓存，避免每次进页面都全量探测。

import { execFile } from "node:child_process";
import { promisify } from "node:util";

const run = promisify(execFile);
const CACHE_TTL_MS = 90_000;
const cache = new Map(); // schoolId -> {at, data}

const LABELS = { 12: "教师画面", 13: "学生区", 20: "电脑画面" };

async function probeStream(url, timeoutMs = 20000) {
  if (!url) return { ok: false, yavg: null, reason: "无地址" };
  try {
    const { stderr } = await run(
      "ffmpeg",
      ["-hide_banner", "-nostats", "-ss", "1", "-i", url, "-frames:v", "1",
       "-vf", "signalstats,metadata=print:key=lavfi.signalstats.YAVG", "-f", "null", "-"],
      { timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024 },
    );
    const m = /YAVG=([\d.]+)/.exec(stderr);
    if (!m) return { ok: false, yavg: null, reason: "无画面数据" };
    const yavg = Number(m[1]);
    return { ok: yavg >= 20, yavg, reason: yavg >= 20 ? "正常" : "黑屏" };
  } catch (e) {
    return { ok: false, yavg: null, reason: "解码失败" };
  }
}

async function pool(items, limit, worker) {
  const out = new Array(items.length);
  let cursor = 0;
  const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (cursor < items.length) {
      const i = cursor++;
      out[i] = await worker(items[i], i);
    }
  });
  await Promise.all(runners);
  return out;
}

export function clearQualityCache(schoolId) {
  if (schoolId) cache.delete(schoolId);
  else cache.clear();
}

/**
 * @param {import("./platform.mjs").PlatformClient} client
 * @param {string} schoolId
 */
export async function roomQuality(client, schoolId) {
  const hit = cache.get(schoolId);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return { ...hit.data, cached: true };

  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageNum=1&pageSize=200`,
  );
  // 不再只扫"标记在播"的教室：标记滞后时会漏掉正在推流的教室。
  // 先对每个教室取一次流（轻量），有流的才逐路探测画面。
  const rooms = eqRes.data || [];

  const results = await pool(rooms, 6, async (room) => {
    let streams = [];
    try {
      const s = await client.json(
        `edu-live/protect/recordEquipment/stream?recordEquipmentId=${room.id}&schoolId=0&targetSchoolId=${schoolId}`,
      );
      streams = s.data || [];
    } catch {
      streams = [];
    }
    const signals = await pool(streams, 4, async (st) => {
      const r = await probeStream(st.hls || st.flv);
      return { no: st.streamNo, label: LABELS[st.streamNo] || `信号${st.streamNo}`, ...r };
    });
    const okCount = signals.filter((x) => x.ok).length;
    return {
      id: room.id,
      name: room.name,
      okCount,
      total: signals.length,
      signals,
    };
  });

  const out = { schoolId, at: Date.now(), rooms: results };
  cache.set(schoolId, { at: Date.now(), data: out });
  return out;
}

/**
 * 单个教室的各路信号健康（用于选择音频源）。
 * 返回 [{no,label,ok,yavg,hls,flv}]
 */
export async function roomSignals(client, equipmentId, schoolId = "0") {
  let streams = [];
  try {
    const s = await client.json(
      `edu-live/protect/recordEquipment/stream?recordEquipmentId=${equipmentId}&schoolId=0&targetSchoolId=${schoolId}`,
    );
    streams = s.data || [];
  } catch {
    streams = [];
  }
  return await pool(streams, 4, async (st) => {
    const r = await probeStream(st.hls || st.flv);
    return {
      no: st.streamNo,
      label: LABELS[st.streamNo] || `信号${st.streamNo}`,
      ok: r.ok,
      yavg: r.yavg,
      hls: st.hls,
      flv: st.flv,
    };
  });
}
