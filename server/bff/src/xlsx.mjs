// 极简 XLSX 读取 + 量表映射（无第三方依赖）。
//
// XLSX 本质是 ZIP：解析中央目录 → inflateRaw 解压 → 读 sharedStrings 与 sheet XML。
// 只支持"六维"这类版式：A=维度 B=评价要点 C=二级指标 D=观察点 E=权重。

import zlib from "node:zlib";

function findEOCD(buf) {
  for (let i = buf.length - 22; i >= 0 && i > buf.length - 65558; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) return i;
  }
  return -1;
}

function readZip(buf) {
  const eocd = findEOCD(buf);
  if (eocd < 0) throw new Error("不是合法的 XLSX（找不到 EOCD）");
  const count = buf.readUInt16LE(eocd + 10);
  let off = buf.readUInt32LE(eocd + 16);
  const entries = {};
  for (let i = 0; i < count; i++) {
    if (buf.readUInt32LE(off) !== 0x02014b50) break;
    const method = buf.readUInt16LE(off + 10);
    const compSize = buf.readUInt32LE(off + 20);
    const nameLen = buf.readUInt16LE(off + 28);
    const extraLen = buf.readUInt16LE(off + 30);
    const commentLen = buf.readUInt16LE(off + 32);
    const localOff = buf.readUInt32LE(off + 42);
    const name = buf.toString("utf8", off + 46, off + 46 + nameLen);
    // 局部头
    const lNameLen = buf.readUInt16LE(localOff + 26);
    const lExtraLen = buf.readUInt16LE(localOff + 28);
    const dataStart = localOff + 30 + lNameLen + lExtraLen;
    const raw = buf.subarray(dataStart, dataStart + compSize);
    try {
      entries[name] = method === 0 ? Buffer.from(raw) : zlib.inflateRawSync(raw);
    } catch {
      entries[name] = null;
    }
    off += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}

function decodeXml(s) {
  return s
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"').replace(/&apos;/g, "'")
    .replace(/&amp;/g, "&");
}

function colIndex(ref) {
  const m = /^([A-Z]+)/.exec(ref || "");
  if (!m) return -1;
  let n = 0;
  for (const ch of m[1]) n = n * 26 + (ch.charCodeAt(0) - 64);
  return n - 1;
}

/** 读取工作簿：返回 { sheetName, rows: string[][] } */
export function readXlsx(buf) {
  const files = readZip(buf);
  const shared = [];
  const ss = files["xl/sharedStrings.xml"];
  if (ss) {
    for (const m of ss.toString("utf8").matchAll(/<si>([\s\S]*?)<\/si>/g)) {
      const texts = [...m[1].matchAll(/<t[^>]*>([\s\S]*?)<\/t>/g)].map((x) => decodeXml(x[1]));
      shared.push(texts.join(""));
    }
  }
  const sheetPath = Object.keys(files).find((k) => /^xl\/worksheets\/sheet\d+\.xml$/.test(k));
  if (!sheetPath) throw new Error("XLSX 中没有工作表");
  const xml = files[sheetPath].toString("utf8");

  const rows = [];
  for (const rm of xml.matchAll(/<row[^>]*>([\s\S]*?)<\/row>/g)) {
    const cells = [];
    for (const cm of rm[1].matchAll(/<c([^>]*)>([\s\S]*?)<\/c>/g)) {
      const attrs = cm[1];
      const body = cm[2];
      const ref = /r="([A-Z]+\d+)"/.exec(attrs)?.[1];
      const type = /t="([^"]+)"/.exec(attrs)?.[1];
      let value = "";
      if (type === "s") {
        const idx = Number(/<v>(\d+)<\/v>/.exec(body)?.[1] ?? -1);
        value = shared[idx] ?? "";
      } else if (type === "inlineStr") {
        value = [...body.matchAll(/<t[^>]*>([\s\S]*?)<\/t>/g)].map((x) => decodeXml(x[1])).join("");
      } else {
        value = decodeXml(/<v>([\s\S]*?)<\/v>/.exec(body)?.[1] ?? "");
      }
      const ci = colIndex(ref);
      if (ci >= 0) cells[ci] = value;
    }
    rows.push(cells);
  }
  const wb = files["xl/workbook.xml"]?.toString("utf8") ?? "";
  const sheetName = decodeXml(/<sheet[^>]*name="([^"]+)"/.exec(wb)?.[1] ?? "量表");
  return { sheetName, rows };
}

const LEVELS = [
  { code: "A", label: "优秀", min: 90, max: 100 },
  { code: "B", label: "良好", min: 80, max: 89 },
  { code: "C", label: "合格", min: 60, max: 79 },
  { code: "D", label: "待改进", min: 0, max: 59 },
];

/** 按"六维"版式把行映射为规范量表 JSON。 */
export function rubricFromRows({ sheetName, rows }) {
  const dims = [];
  let title = sheetName;
  for (const r of rows) {
    const a = (r?.[0] ?? "").toString().trim();
    if (a && /量表/.test(a) && title === sheetName) title = a.replace(/^["“]|["”]$/g, "").trim();
  }
  for (const r of rows) {
    const name = (r?.[0] ?? "").toString().trim();
    const weightRaw = (r?.[4] ?? "").toString().trim();
    const weight = Number(weightRaw);
    if (!name || !Number.isFinite(weight) || weight <= 0 || weight > 100) continue;
    if (/合计|总分|权重/.test(name)) continue;
    const descriptors = (r?.[2] ?? "").toString().split(/\n+/).map((s) => s.trim()).filter(Boolean);
    const obs = (r?.[3] ?? "").toString().split(/[、，,;；]/).map((s) => s.trim()).filter(Boolean);
    dims.push({
      id: `d${dims.length + 1}`,
      order: dims.length + 1,
      code: `dim_${dims.length + 1}`,
      name,
      weight,
      positioning: (r?.[1] ?? "").toString().trim(),
      descriptors,
      observationPoints: obs,
      evidence: { primary: ["transcript"], supporting: [], autoIndicators: [], note: "" },
      prompts: { focus: "", commonMistakes: "" },
    });
  }
  if (dims.length === 0) throw new Error("未能从表中识别出维度（需要 A 列维度名、E 列权重）");

  const sum = dims.reduce((a, b) => a + b.weight, 0);
  if (sum !== 100) {
    // 归一化到 100，避免因小数/合计行导致校验失败
    const scaled = dims.map((d) => Math.round((d.weight / sum) * 100));
    const diff = 100 - scaled.reduce((a, b) => a + b, 0);
    if (diff !== 0) scaled[0] += diff;
    dims.forEach((d, i) => { d.weight = scaled[i]; });
  }

  return {
    schemaVersion: "1.0.0",
    id: `custom-${Date.now()}`,
    name: title || "自定义课堂评价量表",
    version: "1.0.0",
    locale: "zh-CN",
    scoring: {
      method: "weighted_sum",
      dimensionScale: { min: 0, max: 100, step: 1 },
      totalScale: { min: 0, max: 100 },
      allowHalf: false,
      levels: LEVELS,
      anchorNote: "维度分 0-100，按权重加权得总分；无有效证据的维度记 null 而非默认分。",
    },
    dimensions: dims,
    openEnded: [{ id: "q1", label: "您对课堂的评价或建议", type: "long_text", required: false }],
    meta: { totalWeight: 100, importedFrom: "xlsx" },
  };
}
