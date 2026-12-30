// 学校概览：每所学校有多少间教室、几间在播。
//
// 为什么需要：全区 148 所学校里只有少数装了录播设备，
// 而且有设备的学校排在第 2 页。用户挨个点开找教室体验很差。

import { roomStatus } from "./health.mjs";

/** 受限并发执行 */
async function pool(items, limit, fn) {
  const out = new Array(items.length);
  let idx = 0;
  const worker = async () => {
    while (idx < items.length) {
      const i = idx++;
      out[i] = await fn(items[i], i);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length || 1) }, worker));
  return out;
}

const cache = new Map(); // schoolId -> {at, rooms, live}
const TTL = Number(process.env.HEALTH_TTL_MS || 30 * 60_000);

async function countSchool(client, school) {
  const hit = cache.get(school.id);
  if (hit && Date.now() - hit.at < TTL) return { ...school, ...hit.data, cached: true };
  try {
    const r = await client.json(
      `edu-live/public/recordEquipment/page?schoolId=${school.id}&pageNum=1&pageSize=100`,
    );
    const rooms = r?.data || [];
    // 推流正常 = 设备在线（状态非 0），能在需要时拉到流
    const statuses = await Promise.all(
      rooms.map((x) => roomStatus(client, x.id, school.id)),
    );
    const streamOk = statuses.filter((s) => s.online).length;
    if (rooms.length && statuses.every((s) => s.state === null)) {
      authError = "设备状态查询失败（登录可能已过期）";
    }
    const data = {
      rooms: rooms.length,
      streamOk,
      live: rooms.filter((x) => x.ifOnLive === true).length,
    };
    cache.set(school.id, { at: Date.now(), data });
    return { id: school.id, name: school.name, ...data, cached: false };
  } catch {
    return { id: school.id, name: school.name, rooms: -1, live: 0, cached: false };
  }
}

let authError = null;

export async function schoolOverview(client) {
  authError = null;
  const schools = [];
  for (let page = 1; page <= 5; page++) {
    const r = await client.json(`edu-basic/public/school/page?pageIndex=${page}&pageSize=100`);
    const rows = r?.data || [];
    schools.push(...rows);
    const total = r?.query?.recordCount;
    if (rows.length < 100 || (typeof total === "number" && schools.length >= total)) break;
  }

  const out = [];
  const queue = [...schools];
  const worker = async () => {
    while (queue.length) {
      const s = queue.shift();
      out.push(await countSchool(client, s));
    }
  };
  await Promise.all(Array.from({ length: 10 }, worker));

  // 推流正常的排前面，其次教室多的，最后按名称
  out.sort((a, b) =>
    (b.streamOk - a.streamOk) || (b.rooms - a.rooms) || a.name.localeCompare(b.name, "zh"));
  return {
    total: out.length,
    withRooms: out.filter((s) => s.rooms > 0).length,
    streamingSchools: out.filter((s) => s.streamOk > 0).length,
    authError,
    schools: out,
    at: Date.now(),
  };
}

/**
 * 批量学校统计：一次请求返回多所学校的教室数与推流正常数。
 *
 * 客户端逐个学校请求（148 次往返）太慢，这里服务端并发处理，
 * 状态查询走 roomStatus 的 30 分钟缓存，二次访问几乎瞬时。
 */
export async function schoolsStats(client, schoolIds) {
  const results = [];
  const queue = [...schoolIds];

  const worker = async () => {
    while (queue.length) {
      const id = queue.shift();
      try {
        const r = await client.json(
          `edu-live/public/recordEquipment/page?schoolId=${id}&pageIndex=1&pageSize=100`,
        );
        const rooms = r?.data || [];
        // 单校内部再限流，避免一次打开上百个连接被平台限速
        const statuses = await pool(rooms, 8, (x) => roomStatus(client, x.id, id));
        // 状态查询全部失败（令牌失效）→ 不能当作 0 间，抛出由路由返回 401
        if (client.tokenInvalid) throw new Error("设备状态查询失败（登录可能已失效）");
        const streamOk = statuses.filter((s) => s.online).length;
        results.push({ id, rooms: rooms.length, streamOk, live: rooms.filter((x) => x.ifOnLive === true).length });
      } catch (e) {
        // 凭证失效不能记成"0 间"，要抛上去让客户端回登录页
        if (client.tokenInvalid) throw e;
        results.push({ id, rooms: -1, streamOk: 0, live: 0 });
      }
    }
  };

  // 学校级并发 8，状态查询内部已按 30 分钟缓存
  await Promise.all(Array.from({ length: Math.min(8, schoolIds.length || 1) }, worker));
  return { schools: results };
}
