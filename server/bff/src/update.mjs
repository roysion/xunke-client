// 版本检查：读取 GitHub Releases，供客户端"自动升级"。
//
// 仓库是公开的，不需要令牌；加 10 分钟缓存避免频繁打 GitHub。

const REPO = process.env.UPDATE_REPO || "roysion/xunke-client";
// 注意：不能用 /releases/latest —— 它不包含 prerelease，而我们的包都是预发布。
const API = `https://api.github.com/repos/${REPO}/releases?per_page=10`;
const TTL = 10 * 60_000;

let cache = { at: 0, data: null };

function pickAssets(assets) {
  const find = (kw) => assets.find((a) => a.name.includes(kw));
  return {
    android: find("android")?.browser_download_url ?? null,
    ios: find("ios")?.browser_download_url ?? null,
    windows: find("windows")?.browser_download_url ?? null,
    linux: find("linux")?.browser_download_url ?? null,
  };
}

/** 取某平台安装包的直链与建议文件名 */
export function assetFor(release, platform) {
  const assets = release.assets || {};
  const url = assets[platform];
  if (!url) return null;
  const name = decodeURIComponent(url.split("/").pop() || "").split("?")[0];
  return { url, name };
}

export async function latestRelease() {
  if (cache.data && Date.now() - cache.at < TTL) return cache.data;
  const res = await fetch(API, {
    headers: { Accept: "application/vnd.github+json", "User-Agent": "xunke-bff" },
  });
  if (!res.ok) throw new Error(`GitHub ${res.status}`);
  const list = await res.json();
  const r = (Array.isArray(list) ? list : []).find((x) => !x.draft);
  if (!r) throw new Error("没有可用发布");
  const data = {
    version: String(r.tag_name || "").replace(/^v/, ""),
    name: r.name || r.tag_name,
    notes: (r.body || "").slice(0, 2000),
    page: r.html_url,
    publishedAt: r.published_at,
    assets: pickAssets(r.assets || []),
  };
  cache = { at: Date.now(), data };
  return data;
}
