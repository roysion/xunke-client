// 学校概览：每所学校有多少间教室、几间在播。
//
// 为什么需要：全区 148 所学校里只有少数装了录播设备，
// 而且有设备的学校排在第 2 页。用户挨个点开找教室体验很差。

import { roomStatus } from "./health.mjs";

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
