// 教室推流健康：判断"是否能拉到流"，比 ifOnLive 标记更真实。
//
// 用 recordEquipment/stream 探一次（轻量，不解码），60 秒缓存。

import { fetchStatus } from "./streams.mjs";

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
    // 平台说凭证失效：不是"设备离线"，而是会话需要重新登录
    if (!st.success && /凭证失效|重新登录/.test(st.message || "")) {
      client.tokenInvalid = true;
    }
  } catch {}
  const rec = { at: Date.now(), state, online: state !== null && state !== 0 };
  // 查询失败（state=null）不缓存，否则 30 分钟内都会显示"不在线"
  if (state !== null) roomCache.set(id, rec);
  return rec;
}

export function clearRoomStatusCache() {
  roomCache.clear();
}

export async function schoolRoomHealth(client, schoolId) {
  const hit = cache.get(schoolId);
  if (hit && Date.now() - hit.at < TTL) return { ...hit.data, cached: true };

  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageIndex=1&pageSize=100`,
  );
  const rooms = eqRes.data || [];
  if (!rooms.length) {
    const empty = { schoolId, rooms: [], authError: null, at: Date.now() };
    cache.set(schoolId, { at: Date.now(), data: empty });
    return empty;
  }

  // 复用 roomStatus 的 30 分钟缓存：学校列表批量统计时已经把状态查过了，
  // 这里直接命中，不再逐间重新探测（否则 100 间教室要等很久）。
  let authError = null;
  const queue = [...rooms];
  const out = [];
  const worker = async () => {
    while (queue.length) {
      const r = queue.shift();
      const st = await roomStatus(client, r.id, schoolId);
      if (st.state === null) {
        authError = authError || "平台未返回设备状态（登录可能已失效）";
      }
      out.push({
        id: r.id,
        name: r.name,
        ifOnLive: r.ifOnLive === true,
        streamOk: st.online,
        signals: 0,
        state: st.state,
      });
    }
  };
  await Promise.all(Array.from({ length: 8 }, worker));

  // 所有状态都查不到 = 令牌问题，不能当作"全部离线"
  if (out.length && out.every((r) => r.state === null)) {
    client.tokenInvalid = true;
    throw new Error("设备状态查询全部失败（登录可能已失效）");
  }

  const data = { schoolId, rooms: out, authError, at: Date.now() };
  cache.set(schoolId, { at: Date.now(), data });
  return data;
}

export function clearHealthCache(schoolId) {
  if (schoolId) cache.delete(schoolId);
  else cache.clear();
}
