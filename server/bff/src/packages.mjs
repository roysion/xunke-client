// 本地安装包仓库。
//
// 为什么不直接从 GitHub 下载：这台服务器到 objects.githubusercontent.com
// 经常超时（API 通、文件下载站不通）。所以每个版本构建完后把产物放到
// packages/<version>/ 下，由 BFF 直接提供下载，国内速度也更稳。

import fs from "node:fs";
import path from "node:path";

const DIR = process.env.PACKAGE_DIR || path.resolve(process.cwd(), "../../packages");

const FILES = {
  android: "xunke-client-android.apk",
  ios: "xunke-client-ios-unsigned.ipa",
  windows: "xunke-client-windows-x64.zip",
  linux: "xunke-client-linux-amd64.deb",
};

function cmpVersion(a, b) {
  const pa = a.split(".").map((x) => parseInt(x, 10) || 0);
  const pb = b.split(".").map((x) => parseInt(x, 10) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] ?? 0;
    const y = pb[i] ?? 0;
    if (x !== y) return x - y;
  }
  return 0;
}

/** 本地已有的最新版本（按目录名排序） */
export function latestLocalVersion() {
  if (!fs.existsSync(DIR)) return null;
  const versions = fs
    .readdirSync(DIR, { withFileTypes: true })
    .filter((d) => d.isDirectory() && /^\d+\.\d+\.\d+$/.test(d.name))
    .map((d) => d.name);
  if (!versions.length) return null;
  versions.sort(cmpVersion);
  return versions[versions.length - 1];
}

export function packagePath(version, platform) {
  const name = FILES[platform];
  if (!name) return null;
  const p = path.join(DIR, version, name);
  return fs.existsSync(p) ? p : null;
}

export function localPackageInfo() {
  const version = latestLocalVersion();
  if (!version) return { version: null, platforms: [] };
  const platforms = Object.keys(FILES).filter((k) => packagePath(version, k));
  return { version, platforms, files: FILES };
}
