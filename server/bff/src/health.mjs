// 教室推流健康：判断"是否能拉到流"，比 ifOnLive 标记更真实。
//
// 用 recordEquipment/stream 探一次（轻量，不解码），60 秒缓存。

import { fetchStreams, fetchStatus } from "./streams.mjs";

const cache = new Map(); // schoolId -> {at, data}
const roomCache = new Map(); // roomId -> {at, state, streamOk}
const TTL = Number(process.env.HEALTH_TTL_MS || 30 * 60_000); // 30 分钟内复用探测结果

/** 单间教室的状态（30 分钟内复用），state: 0=离线，其它=在线可拉流 */
export async function roomStatus(client, id, schoolId = "0") {
  const hit = roomCache.get(id);
  if (hit && Date.now() - hit.at < TTL) return hit;
  let state = null;
  try {
    const st = await fetchStatus(client, id, schoolId);
    if (st.success) state = st.data;
  } catch {}
  const rec = { at: Date.now(), state, online: state !== null && state !== 0 };
  roomCache.set(id, rec);
  return rec;
}

export function clearRoomStatusCache() {
  roomCache.clear();
}

export async function schoolRoomHealth(client, schoolId) {
  const hit = cache.get(schoolId);
  if (hit && Date.now() - hit.at < TTL) return { ...hit.data, cached: true };

  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageNum=1&pageSize=200`,
  );
  const rooms = eqRes.data || [];

  let authError = null;
  const out = [];

  // 先用一间教室探路：鉴权失败就不要把全校扫一遍（否则一间 6 次请求，很慢）
  if (rooms.length) {
    const probe = await fetchStatus(client, rooms[0].id, schoolId);
    if (!probe.success && /凭证失效|权限不足|重新登录/.test(probe.message || "")) {
      return {
        schoolId,
        rooms: rooms.map((r) => ({ id: r.id, name: r.name, ifOnLive: r.ifOnLive === true, streamOk: false, signals: 0, state: null })),
        authError: probe.message || "登录已失效",
        at: Date.now(),
      };
    }
  }
  const queue = [...rooms];
  const worker = async () => {
    while (queue.length) {
      const r = queue.shift();
      // 关键：平台 stream 接口只对"正在直播"的设备返回地址，
      // 未开播的教室要先用 startLiveF 启动才拿得到流（网页端就是这么做的）。
      // 所以判断"可拉流"要看设备状态：0=离线，其它=在线可启动。
      let state = null;
      let streamOk = false;
      let signals = 0;
      try {
        const st = await fetchStatus(client, r.id, schoolId);
        if (st.success) state = st.data;
        const s = await fetchStreams(client, r.id, schoolId, { maxVariants: 1 });
        signals = s.streams.length;
        streamOk = s.ok || (state !== null && state !== 0);
        if (!st.success && !s.ok) {
          const msg = st.message || "";
          if (/凭证失效|权限不足|重新登录/.test(msg)) {
            authError = msg;
          } else if (!msg) {
            authError = authError || "平台未返回设备状态（登录可能已失效）";
          }
        }
      } catch {
        streamOk = false;
      }
      out.push({ id: r.id, name: r.name, ifOnLive: r.ifOnLive === true, streamOk, signals, state });
    }
  };
  await Promise.all(Array.from({ length: 6 }, worker));

  const data = { schoolId, rooms: out, authError, at: Date.now() };
  cache.set(schoolId, { at: Date.now(), data });
  return data;
}

export function clearHealthCache(schoolId) {
  if (schoolId) cache.delete(schoolId);
  else cache.clear();
}
