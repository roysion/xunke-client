// 统一取流入口：参数组合按实测顺序重试。
//
// 踩过的坑：区域账号调 protect 接口时传 targetSchoolId 会被判「当前账号权限不足」，
// 导致所有探测都以为"没有推流"。正确顺序是 schoolId=0 优先。

const VARIANTS = (schoolId) => {
  const list = [{ schoolId: "0" }, { schoolId: "0", targetSchoolId: schoolId }, { schoolId }];
  const seen = new Set();
  return list.filter((v) => {
    const k = JSON.stringify(v);
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
};

/**
 * 取教室各路信号。返回 {ok, streams, attempts}
 * streams: [{streamNo, hls, flv, ...}]
 */
export async function fetchStreams(client, equipmentId, schoolId = "0", { maxVariants = 3 } = {}) {
  const attempts = [];
  let tried = 0;
  for (const v of VARIANTS(schoolId)) {
    if (tried >= maxVariants) break;
    tried += 1;
    const qs = new URLSearchParams({ recordEquipmentId: equipmentId, ...v }).toString();
    try {
      const r = await client.json(`edu-live/protect/recordEquipment/stream?${qs}`);
      const n = Array.isArray(r.data) ? r.data.length : 0;
      attempts.push({ params: v, ok: r.success, n, msg: r.success ? undefined : r.message });
      if (r.success && n > 0) return { ok: true, streams: r.data, attempts };
      // 鉴权类错误换参数也没用，直接结束，避免一间教室打 3 次
      if (/凭证失效|权限不足|重新登录/.test(r.message || "")) break;
    } catch (e) {
      attempts.push({ params: v, ok: false, msg: String(e.message || e) });
    }
  }
  return { ok: false, streams: [], attempts };
}

/** 设备状态（queryStatusF），同样做参数重试。 */
export async function fetchStatus(client, equipmentId, schoolId = "0") {
  let lastMessage = "";
  let lastCode = null;
  for (const v of VARIANTS(schoolId)) {
    const qs = new URLSearchParams({ id: equipmentId, ...v }).toString();
    try {
      const r = await client.json(`edu-live/protect/recordEquipment/queryStatusF?${qs}`);
      if (r.success) return r;
      lastMessage = r.message || lastMessage;
      lastCode = r.code ?? lastCode;
      if (/凭证失效|权限不足|重新登录/.test(r.message || "")) break;
    } catch (e) {
      lastMessage = lastMessage || String(e.message || e);
    }
  }
  return { success: false, message: lastMessage, code: lastCode };
}
