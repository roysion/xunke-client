// 教室开流：查状态 → 必要时启动 → 取流。
//
// 重要经验（踩过的坑）：
//   平台的 stream/streamF 每调用一次可能占用设备的一条"推流地址"，
//   反复用不同参数组合重试会把配额用尽，报「设备推流地址已达上限」。
//   所以这里严格限制调用次数：每个接口最多 1–2 次，且只带实测有效的参数。

import { fetchStatus, fetchStreams } from "./streams.mjs";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// 记录哪些教室刚因配额失败，短时间内不再重复尝试
const quotaCooldown = new Map(); // id -> timestamp
const COOLDOWN_MS = 60_000;

const QUOTA_RE = /推流地址已达上限|已达上限|no available|limit/i;

/** 从尝试记录里找出真正成功的那次调用 */
function _via(attempts) {
  const hit = [...(attempts || [])].reverse().find((a) => a.ok && (a.n ?? 0) > 0);
  return hit ? hit.step : null;
}

export async function openRoom(client, { equipmentId, schoolId = "0" }) {
  const attempts = [];
  const since = quotaCooldown.get(equipmentId);
  if (since && Date.now() - since < COOLDOWN_MS) {
    return {
      ok: false,
      started: false,
      status: null,
      streams: [],
      attempts,
      message: "设备推流通道刚被占满，请 1 分钟后重试",
      retryAfterSec: Math.ceil((COOLDOWN_MS - (Date.now() - since)) / 1000),
    };
  }

  // 1) 状态（一次，内部只在鉴权失败时停止）
  const st = await fetchStatus(client, equipmentId, schoolId);
  attempts.push({ step: "queryStatusF", ok: st.success, state: st.data, msg: st.message });
  const state = st.success ? st.data : null;

  if (st.success && state === 0) {
    return {
      ok: false, started: false, status: 0, streams: [], attempts,
      message: "设备离线（平台状态 0）",
    };
  }

  // 2) 未开播才启动，且只启动一次
  let started = false;
  if (!st.success || state !== 1) {
    const qs = new URLSearchParams({ id: equipmentId, schoolId: "0" }).toString();
    try {
      const r = await client.json(`edu-live/protect/recordEquipment/startLiveF?${qs}`);
      started = r.success === true;
      attempts.push({ step: "startLiveF", ok: r.success, msg: r.message });
    } catch (e) {
      attempts.push({ step: "startLiveF", ok: false, msg: String(e.message || e) });
    }
    if (started) {
      // 等设备起来，最多 6 次 × 1.2s
      for (let i = 0; i < 6; i++) {
        await sleep(1200);
        const s2 = await fetchStatus(client, equipmentId, schoolId);
        if (s2.success && s2.data === 1) break;
      }
    }
  }

  // 3) 取流：只调 stream 一次；配额报错时等 3 秒再试一次
  // 设备启动直播后各路画面是陆续上线的，第一次可能只拿到 1 路，
  // 这里在「少于 3 路」时补查一次（查询不占推流配额）。
  for (let round = 0; round < 2; round++) {
    const r = await fetchStreams(client, equipmentId, schoolId, { maxVariants: 2 });
    attempts.push({ step: "stream", ok: r.ok, n: r.streams.length, msg: r.attempts?.[0]?.msg });
    if (r.ok && r.streams.length) {
      quotaCooldown.delete(equipmentId);
      if (r.streams.length >= 3) {
        return { ok: true, started, status: 1, streams: r.streams, attempts };
      }
      // 只有 1–2 路：等 2.5 秒再查一次，看其他画面是否上线
      await sleep(2500);
      const again = await fetchStreams(client, equipmentId, schoolId, { maxVariants: 2 });
      attempts.push({ step: "stream(retry)", ok: again.ok, n: again.streams.length });
      if (again.ok && again.streams.length > r.streams.length) {
        return { ok: true, started, status: 1, streams: again.streams, attempts, via: _via(attempts) };
      }
      return { ok: true, started, status: 1, streams: r.streams, attempts, partial: true, via: _via(r.attempts) };
    }
    const quota = QUOTA_RE.test(String(r.attempts?.[0]?.msg || ""));
    if (quota) {
      quotaCooldown.set(equipmentId, Date.now());
      if (round === 0) {
        await sleep(3000);
        continue;
      }
      return {
        ok: false, started, status: state, streams: [], attempts,
        message: "设备推流通道已满（平台侧限制），请隔 1 分钟再试",
        retryAfterSec: 60,
      };
    }
    break;
  }

  return {
    ok: false,
    started,
    status: state,
    streams: [],
    attempts,
    message: started ? "已启动直播但仍无画面，请稍后重试" : "取流失败",
  };
}
