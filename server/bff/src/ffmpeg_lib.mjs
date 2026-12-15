// 三路合成工具：左大右二（1920x720）。
//
// 布局：教师/主讲 1280x720 在左；另两路 640x360 依次排在右列。

export const CANVAS_W = 1920;
export const CANVAS_H = 720;
const BIG_W = 1280;
const SMALL_W = 640;
const SMALL_H = 360;

/**
 * 生成 xstack 滤镜。inputs 顺序即主/副/副。
 * 少于 3 路时自动退化为横向或单画面。
 */
export function compositeFilter(n) {
  if (n <= 1) {
    return {
      filter:
        "[0:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2," +
        "fps=25,setpts=N/25/TB[v]",
      out: "v",
    };
  }
  if (n === 2) {
    return {
      filter:
        "[0:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2[a];" +
        "[1:v]scale=640:720:force_original_aspect_ratio=decrease,pad=640:720:(ow-iw)/2:(oh-ih)/2[b];" +
        "[a][b]hstack=inputs=2,fps=25,setpts=N/25/TB[v]",
      out: "v",
    };
  }
  return {
    filter:
      `[0:v]scale=${BIG_W}:${CANVAS_H}:force_original_aspect_ratio=decrease,pad=${BIG_W}:${CANVAS_H}:(ow-iw)/2:(oh-ih)/2[a];` +
      `[1:v]scale=${SMALL_W}:${SMALL_H}:force_original_aspect_ratio=decrease,pad=${SMALL_W}:${SMALL_H}:(ow-iw)/2:(oh-ih)/2[b];` +
      `[2:v]scale=${SMALL_W}:${SMALL_H}:force_original_aspect_ratio=decrease,pad=${SMALL_W}:${SMALL_H}:(ow-iw)/2:(oh-ih)/2[c];` +
      `[a][b][c]xstack=inputs=3:layout=0_0|${BIG_W}_0|${BIG_W}_${SMALL_H}:fill=black,fps=25,setpts=N/25/TB[v]`,
    out: "v",
  };
}

/**
 * 音频混流：电脑音频 + 人声（学生或教师）。
 * 只给一路时不混。
 */
export function audioFilter(indices) {
  if (indices.length === 0) return null;
  // HLS 直播流的时间戳在分片边界会回跳/断档，直接映射会让编码器丢弃音频包，
  // 表现为录出来的视频声音断续（实测每 8 秒丢 4 秒）。
  // aresample=async 会用静音补齐时间戳空洞；first_pts=0 保证从 0 开始。
  const FIX = "aresample=async=1:first_pts=0:min_hard_comp=0.01,asetpts=N/SR/TB";
  if (indices.length === 1) {
    return { filter: `[${indices[0]}:a]${FIX}[aout]`, out: "aout" };
  }
  const inputs = indices.map((i) => `[${i}:a]${FIX}[a${i}]`).join(";");
  const refs = indices.map((i) => `[a${i}]`).join("");
  return {
    filter: `${inputs};${refs}amix=inputs=${indices.length}:duration=longest:dropout_transition=0:normalize=0[aout]`,
    out: "aout",
  };
}
