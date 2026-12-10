// 教室推流健康：判断"是否能拉到流"，比 ifOnLive 标记更真实。
//
// 用 recordEquipment/stream 探一次（轻量，不解码），60 秒缓存。

import { fetchStreams } from "./streams.mjs";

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
      let streamOk = false;
      let signals = 0;
      try {
        const s = await fetchStreams(client, r.id, schoolId);
        signals = s.streams.length;
        streamOk = s.ok;
        if (!s.ok && s.attempts.every((a) => /凭证失效|权限不足/.test(a.msg || ""))) {
          authError = s.attempts[0]?.msg || "登录状态异常";
        }
      } catch {
        streamOk = false;
      }
      out.push({ id: r.id, name: r.name, ifOnLive: r.ifOnLive === true, streamOk, signals });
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
