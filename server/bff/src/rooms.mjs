// 教室开流：对齐移动端网页的真实流程。
//
// 关键发现（读 mobile.html JS + 客户端诊断）：
//   1) 区域账号必须同时带 `targetSchoolId`（要看的学校）与 `schoolId`（令牌作用域，通常 0），
//      只带 schoolId 会被判「当前账号权限不足」。
//   2) 设备没在推流时，网页端会调 startLiveF 主动启动推流，再取流。
//
// 因此这里对每个调用做参数矩阵重试，并把每次结果记入 attempts，方便客户端排错。

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function variants(schoolId) {
  const list = [
    { schoolId: "0", targetSchoolId: schoolId },
    { schoolId: "0" },
    { schoolId },
    { schoolId, targetSchoolId: schoolId },
  ];
  // 去重（schoolId 可能就是 0）
  const seen = new Set();
  return list.filter((v) => {
    const k = JSON.stringify(v);
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

async function call(client, path, params, schoolId, attempts) {
  for (const v of variants(schoolId)) {
    const qs = new URLSearchParams({ ...params, ...v }).toString();
    let r;
    try {
      r = await client.json(`${path}?${qs}`);
    } catch (e) {
      r = { success: false, message: String(e.message || e) };
    }
    const n = Array.isArray(r.data) ? r.data.length : r.data ?? null;
    const relogin = r.code === "-10000" || /登录凭证失效/.test(r.message || "");
    attempts.push({
      step: path.split("/").pop(),
      params: v,
      ok: r.success,
      n,
      code: r.code ?? undefined,
      msg: r.success ? undefined : r.message,
      relogin: relogin || undefined,
    });
    if (r.success) return r;
  }
  return { success: false, message: "所有参数组合均失败" };
}

export async function openRoom(client, { equipmentId, schoolId = "0" }) {
  const attempts = [];
  let status = await call(client, "edu-live/protect/recordEquipment/queryStatusF", { id: equipmentId }, schoolId, attempts);

  let started = false;
  if (!status.success || status.data !== 1) {
    const s = await call(client, "edu-live/protect/recordEquipment/startLiveF", { id: equipmentId }, schoolId, attempts);
    started = !!s.success;
    if (started) {
      for (let i = 0; i < 6; i++) {
        await sleep(1200);
        const st = await call(client, "edu-live/protect/recordEquipment/queryStatusF", { id: equipmentId }, schoolId, attempts);
        if (st.success && st.data === 1) {
          status = st;
          break;
        }
      }
    }
  }

  const streamPaths = [
    ["edu-live/protect/recordEquipment/streamF", { id: equipmentId }],
    ["edu-live/protect/recordEquipment/stream", { recordEquipmentId: equipmentId }],
    ["edu-live/protect/live/liveStream", { id: equipmentId }],
  ];
  for (const [path, params] of streamPaths) {
    const r = await call(client, path, params, schoolId, attempts);
    if (r.success && Array.isArray(r.data) && r.data.length > 0) {
      return { ok: true, started, status: status?.data ?? null, streams: r.data, attempts };
    }
  }

  const needRelogin = attempts.some((a) => a.relogin);
  return {
    ok: false,
    started,
    status: status?.data ?? null,
    streams: [],
    attempts,
    relogin: needRelogin || undefined,
    message: needRelogin
      ? "登录凭证已失效，请重新登录后重试"
      :
      status?.success && status.data === 0
        ? "设备离线（平台状态 0）"
        : "已尝试启动直播并取流，仍无画面",
  };
}
