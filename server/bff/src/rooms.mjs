// 教室开流：对齐移动端网页的真实流程。
//
// 实测结论（读 mobile.html 的 JS）：
//   1) 先查设备状态 queryStatusF：0=离线, 1=已开播, 其他=待启动
//   2) 未开播则调 startLiveF 主动启动推流（网页端因此"大部分教室都能打开"）
//   3) 再取流：优先 streamF，其次 stream(recordEquipmentId)，最后 liveStream
//
// 我们之前只做了第 3 步，所以未开播的教室全部失败。

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function tryJson(client, path, params) {
  const qs = new URLSearchParams(params).toString();
  try {
    return await client.json(`${path}?${qs}`);
  } catch (e) {
    return { success: false, message: String(e.message || e) };
  }
}

export async function openRoom(client, { equipmentId, schoolId = "0" }) {
  const attempts = [];
  let status = await tryJson(client, "edu-live/protect/recordEquipment/queryStatusF", {
    id: equipmentId,
    schoolId,
  });
  attempts.push({ step: "queryStatusF", ok: status.success, state: status.data, msg: status.message });

  let started = false;
  // 0 = 设备离线，不必启动；其余非 1 的尝试启动
  if (!status.success || status.data !== 1) {
    const s = await tryJson(client, "edu-live/protect/recordEquipment/startLiveF", {
      id: equipmentId,
      schoolId,
    });
    attempts.push({ step: "startLiveF", ok: s.success, msg: s.message });
    started = !!s.success;
    if (started) {
      for (let i = 0; i < 6; i++) {
        await sleep(1200);
        const st = await tryJson(client, "edu-live/protect/recordEquipment/queryStatusF", {
          id: equipmentId,
          schoolId,
        });
        if (st.success && st.data === 1) {
          status = st;
          attempts.push({ step: "poll", ok: true, after_s: (i + 1) * 1.2 });
          break;
        }
      }
    }
  }

  const candidates = [
    ["edu-live/protect/recordEquipment/streamF", { id: equipmentId, schoolId }],
    ["edu-live/protect/recordEquipment/stream", { recordEquipmentId: equipmentId, schoolId }],
    ["edu-live/protect/live/liveStream", { id: equipmentId, schoolId }],
  ];

  for (const [path, params] of candidates) {
    const r = await tryJson(client, path, params);
    const n = (r.data || []).length;
    attempts.push({ step: path.split("/").pop(), ok: r.success, n, msg: r.message });
    if (r.success && n > 0) {
      return { ok: true, started, status: status?.data ?? null, streams: r.data, attempts };
    }
  }

  return {
    ok: false,
    started,
    status: status?.data ?? null,
    streams: [],
    attempts,
    message:
      status?.success && status.data === 0
        ? "设备离线（平台状态 0）"
        : "已尝试启动直播并取流，仍无画面",
  };
}
