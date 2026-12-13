// 教室信号质量探测：判断每路信号是否"正常"（能解码且画面非黑）。
//
// 判据：ffmpeg signalstats 的 YAVG（平均亮度）。
//   YAVG ≈ 16  → 纯黑（HDMI 未接 / 无信号）
//   YAVG >= 20 → 有画面
// 结果缓存，避免每次进页面都全量探测。

import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { roomStatus } from "./health.mjs";
import { openRoom } from "./rooms.mjs";

const run = promisify(execFile);
const CACHE_TTL_MS = Number(process.env.HEALTH_TTL_MS || 30 * 60_000); // 30 分钟
const cache = new Map(); // roomId -> {at, data}

const LABELS = { 12: "教师画面", 13: "学生画面", 20: "电脑画面" };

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
  if (!schoolId) {
    cache.clear();
    return;
  }
  for (const [key, v] of [...cache.entries()]) {
    if (v?.data?.schoolId === schoolId) cache.delete(key);
  }
}

/**
 * @param {import("./platform.mjs").PlatformClient} client
 * @param {string} schoolId
 */
/**
 * 单间教室的信号探测（30 分钟缓存）。
 * 返回 {id,name,okCount,total,signals,state,phase}
 *   phase: offline(设备离线) / idle(在线但未推流) / live(可探测)
 */
export async function roomQualityOne(client, room, schoolId) {
  const hit = cache.get(room.id);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.data;

  const st = await roomStatus(client, room.id, schoolId); // 复用 30 分钟状态缓存

  // 离线设备不必再取流（省请求）
  if (st.state === 0) {
    const offline = {
      id: room.id,
      schoolId,
      name: room.name,
      okCount: 0,
      total: 0,
      signals: [],
      state: 0,
      phase: "offline",
    };
    cache.set(room.id, { at: Date.now(), data: offline });
    return offline;
  }

  // 关键：未开播的教室要先「启动直播」才拿得到地址——
  // App 里打开教室就是这么做的，所以点进去能看到画面。
  // 探测若只取流不启动，就会一直误判成"无流"。
  let streams = [];
  try {
    const opened = await openRoom(client, { equipmentId: room.id, schoolId });
    streams = opened.streams || [];
  } catch {
    streams = [];
  }

  const signals = await pool(streams, 3, async (sig) => {
    const r = await probeStream(sig.hls || sig.flv);
    return { no: sig.streamNo, label: LABELS[sig.streamNo] || `信号${sig.streamNo}`, ...r };
  });
  const okCount = signals.filter((x) => x.ok).length;

  const data = {
    id: room.id,
    schoolId,
    name: room.name,
    okCount,
    total: signals.length,
    signals,
    state: st.state,
    // unknown = 设备显示已开播但取不到地址（配额/接口问题），不能谎称未开播
    // 能取到流并探测到画面 → live；离线 → offline；其余 → idle（未开播且启动失败）
    phase: st.state === 0 ? "offline" : signals.length > 0 ? "live" : "idle",
  };
  cache.set(room.id, { at: Date.now(), data });
  return data;
}

/** 全量探测（保留给内部调用） */
export async function roomQuality(client, schoolId) {
  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageIndex=1&pageSize=100`,
  );
  const rooms = eqRes.data || [];
  const results = await pool(rooms, 2, (r) => roomQualityOne(client, r, schoolId));
  return { schoolId, at: Date.now(), rooms: results };
}

/** 按 id 批量探测（客户端分批调用，边探边显示） */
export async function roomQualityBatch(client, schoolId, ids) {
  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageIndex=1&pageSize=100`,
  );
  const byId = new Map((eqRes.data || []).map((r) => [r.id, r]));
  const targets = ids.map((id) => byId.get(id)).filter(Boolean);
  const rooms = await pool(targets, 2, (r) => roomQualityOne(client, r, schoolId));
  return { schoolId, at: Date.now(), rooms };
}

/**
 * 单个教室的各路信号健康（用于选择音频源）。
 * 返回 [{no,label,ok,yavg,hls,flv}]
 */
export async function roomSignals(client, equipmentId, schoolId = "0") {
  let streams = [];
  try {
    const s = await fetchStreams(client, equipmentId, schoolId);
    streams = s.streams;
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
