// 首页聚合：学校数 / 今日场次 / 当前在播教室数。
// 在播数需要扫描各校设备，用并发 + 缓存控制耗时。

const CACHE_TTL_MS = 120_000;
let cache = { at: 0, data: null };

async function pool(items, limit, worker) {
  const out = [];
  let cursor = 0;
  const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (cursor < items.length) {
      const i = cursor++;
      out[i] = await worker(items[i]);
    }
  });
  await Promise.all(runners);
  return out;
}

function todayRange() {
  const d = new Date(Date.now() + 8 * 3600_000); // +0800
  const p = (n) => String(n).padStart(2, "0");
  const day = `${d.getUTCFullYear()}-${p(d.getUTCMonth() + 1)}-${p(d.getUTCDate())}`;
  return { ge: `${day} 00:00:00`, le: `${day} 23:59:59` };
}

export async function homeSummary(client) {
  if (cache.data && Date.now() - cache.at < CACHE_TTL_MS) return { ...cache.data, cached: true };

  const schoolsRes = await client.json("edu-basic/public/school/page?pageIndex=1&pageSize=1");
  const schools = schoolsRes?.query?.recordCount ?? 0;

  const { ge, le } = todayRange();
  const q = `startTimeGe=${encodeURIComponent(ge)}&startTimeLe=${encodeURIComponent(le)}` +
            `&endTimeGe=${encodeURIComponent(ge)}&endTimeLe=${encodeURIComponent(le)}`;
  let today = { total: 0, live: 0, ended: 0, items: [] };
  try {
    const lm = await client.json(`edu-live/public/live/listForMonth?${q}`);
    const items = (lm?.data?.[0]?.dateList) || [];
    today = {
      total: items.length,
      live: items.filter((i) => i.liveState === 1).length,
      ended: items.filter((i) => i.liveState === 2).length,
      items: items.slice(0, 10).map((i) => ({
        id: i.id,
        schoolId: i.schoolId,
        school: i.schoolName,
        room: i.presenterRecordEquipmentName,
        subject: i.categoryName,
        start: i.startTime,
        end: i.endTime,
        state: i.liveState,
        stateText: i.liveStateText,
      })),
    };
  } catch {
    /* 平台偶发失败不影响其它数字 */
  }

  // 扫描各校在播设备（并发 8），同时收集明细供"在播教室"列表使用
  let liveRooms = 0;
  let scanned = 0;
  const rooms = [];
  try {
    // 学校共 148 所、平台每页上限 100，必须翻页，否则会漏掉后 48 所（有设备的都在里面）
    const list = [];
    for (let page = 1; page <= 5; page++) {
      const r = await client.json(`edu-basic/public/school/page?pageIndex=${page}&pageSize=100`);
      const rows = r?.data || [];
      list.push(...rows);
      const total = r?.query?.recordCount;
      if (rows.length < 100 || (typeof total === "number" && list.length >= total)) break;
    }
    const per = await pool(list, 8, async (s) => {
      try {
        const r = await client.json(
          `edu-live/public/recordEquipment/page?schoolId=${s.id}&pageNum=1&pageSize=200`,
        );
        return (r?.data || [])
          .filter((x) => x.ifOnLive === true)
          .map((x) => ({ schoolId: s.id, school: s.name, equipmentId: x.id, room: x.name }));
      } catch {
        return [];
      }
    });
    for (const arr of per) rooms.push(...arr);
    liveRooms = rooms.length;
    scanned = list.length;
  } catch {
    /* ignore */
  }

  const data = { schools, today, liveRooms, liveRoomList: rooms, scannedSchools: scanned, generatedAt: Date.now() };
  cache = { at: Date.now(), data };
  return data;
}

export function clearSummaryCache() {
  cache = { at: 0, data: null };
}
