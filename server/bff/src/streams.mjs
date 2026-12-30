// 取流：优先用网页端实际调用的 streamF?id= 接口。
//
// 经验：stream?recordEquipmentId= 在某些状态下只返回主画面（教师），
// 而网页用的 streamF?id= 能拿到全部三路，所以顺序是 streamF → stream。

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** 单次调用：指定接口 + 参数 */
async function callOnce(client, path, params) {
  const qs = new URLSearchParams(params).toString();
  try {
    const r = await client.json(`${path}?${qs}`);
    const n = Array.isArray(r.data) ? r.data.length : 0;
    return { ok: r.success === true, n, data: r.data, msg: r.message, code: r.code };
  } catch (e) {
    return { ok: false, n: 0, data: null, msg: String(e.message || e) };
  }
}

/**
 * 取教室各路信号。
 * 依次尝试：streamF(id) → stream(recordEquipmentId)，各带 schoolId=0。
 * maxVariants 控制最多试几个接口（避免把设备推流配额打满）。
 */
export async function fetchStreams(client, equipmentId, schoolId = "0", { maxVariants = 2 } = {}) {
  const attempts = [];
  const candidates = [
    ["edu-live/protect/recordEquipment/streamF", { id: equipmentId, schoolId: "0" }],
    ["edu-live/protect/recordEquipment/stream", { recordEquipmentId: equipmentId, schoolId: "0" }],
  ].slice(0, Math.max(1, maxVariants));

  let best = { ok: false, streams: [], attempts };

  for (const [path, params] of candidates) {
    const r = await callOnce(client, path, params);
    const name = path.split("/").pop();
    attempts.push({ step: name, ok: r.ok, n: r.n, msg: r.msg });

    if (r.ok && r.n > 0) {
      if (r.n > best.streams.length) {
        best = { ok: true, streams: r.data, attempts };
      }
      if (r.n >= 3) return { ok: true, streams: r.data, attempts };
    }
    if (/凭证失效|权限不足|重新登录/.test(r.msg || "")) break;
  }

  // 都拿不到时再试一次 live/liveStream（直播会话）
  if (!best.ok && maxVariants >= 3) {
    const r = await callOnce(client, "edu-live/protect/live/liveStream", { id: equipmentId, schoolId: "0" });
    attempts.push({ step: "liveStream", ok: r.ok, n: r.n, msg: r.msg });
    if (r.ok && r.n > 0) best = { ok: true, streams: r.data, attempts };
  }

  return best;
}

/** 设备状态：多个接口/参数变体依次尝试，返回 {success,data,message} */
export async function fetchStatus(client, equipmentId, schoolId = "0") {
  let lastMessage = "";
  let lastCode = null;
  const variants = [
    ["edu-live/protect/recordEquipment/queryStatusF", { schoolId: "0" }],
    ["edu-live/protect/recordEquipment/queryStatusF", { schoolId: "0", targetSchoolId: schoolId }],
    ["edu-live/protect/recordEquipment/queryStatusF", { schoolId }],
    ["edu-live/protect/recordEquipment/queryStatus", { schoolId: "0" }],
    ["edu-live/protect/applet/recordEquipment/v1/state", { schoolId: "0" }],
  ];
  for (const [path, params] of variants) {
    const qs = new URLSearchParams({ id: equipmentId, ...params }).toString();
    try {
      const r = await client.json(`${path}?${qs}`);
      if (r.success) return { ...r, via: path.split("/").pop() };
      lastMessage = r.message || lastMessage;
      lastCode = r.code ?? lastCode;
      // 凭证失效才停；权限不足换接口/参数可能就能查到
      if (/凭证失效|重新登录/.test(r.message || "")) break;
    } catch (e) {
      lastMessage = lastMessage || String(e.message || e);
    }
  }
  return { success: false, message: lastMessage, code: lastCode };
}
