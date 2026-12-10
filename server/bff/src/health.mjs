// 教室推流健康：判断"是否能拉到流"，比 ifOnLive 标记更真实。
//
// 用 recordEquipment/stream 探一次（轻量，不解码），60 秒缓存。

import { fetchStreams, fetchStatus } from "./streams.mjs";

const cache = new Map(); // schoolId -> {at, data}
const TTL = 60_000;

export async function schoolRoomHealth(client, schoolId) {
  const hit = cache.get(schoolId);
  if (hit && Date.now() - hit.at < TTL) return { ...hit.data, cached: true };

  const eqRes = await client.json(
    `edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageNum=1&pageSize=200`,
  );
  const rooms = eqRes.data || [];

  let authError = null;
  const out = [];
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
        const s = await fetchStreams(client, r.id, schoolId);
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
