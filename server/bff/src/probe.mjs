// 教室取流诊断：把平台各个相关接口的原始返回都抓出来。
//
// 用于定位"网页有三路、我们拿不到"的问题——不同账号/设备状态下
// 各接口返回差异很大，只有看到原始响应才能判断该用哪个。

const CALLS = [
  ["queryStatusF", (id, sid) => `edu-live/protect/recordEquipment/queryStatusF?id=${id}&schoolId=0`],
  ["streamF(id)", (id) => `edu-live/protect/recordEquipment/streamF?id=${id}&schoolId=0`],
  ["stream(recordEquipmentId)", (id) => `edu-live/protect/recordEquipment/stream?recordEquipmentId=${id}&schoolId=0`],
  ["appletState", (id) => `edu-live/protect/applet/recordEquipment/v1/state?id=${id}&schoolId=0`],
  ["streamConst", (id) => `edu-live/protect/applet/recordEquipment/v1/streamConst?id=${id}&schoolId=0`],
  ["liveStream", (id) => `edu-live/protect/live/liveStream?id=${id}&schoolId=0`],
];

export async function probeRoom(client, { id, schoolId = "0" }) {
  const out = [];
  for (const [name, build] of CALLS) {
    const path = build(id, schoolId);
    try {
      const r = await client.json(path);
      const data = r?.data;
      let summary;
      if (Array.isArray(data)) {
        summary = data.map((x) => ({
          no: x.streamNo,
          hasHls: !!x.hls,
          hasFlv: !!x.flv,
        }));
      } else {
        summary = data;
      }
      out.push({
        call: name,
        ok: r?.success === true,
        code: r?.code ?? null,
        message: r?.message ?? null,
        data: summary,
      });
    } catch (e) {
      out.push({ call: name, ok: false, error: String(e.message || e) });
    }
  }
  return { id, schoolId, calls: out, at: Date.now() };
}
