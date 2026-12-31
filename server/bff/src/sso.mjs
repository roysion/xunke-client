// 州教育云（www.ynwsjy.cn）原生短信登录 + OAuth 授权。
//
// 为什么不用内嵌 WebView：州平台页面在 App 的 WebView 里会白屏（页面依赖
// localStorage 路由、第三方脚本等），而且本地登录态过期后授权页会丢掉
// redirect_uri。这里直接调用州平台登录页用到的同一组接口：
//   ① GET  /api/auth/sms/loginShortNote?mobile=...        发送短信验证码
//   ② POST /api/auth/login/smsLogin                      手机号+验证码 → state token
//   ③ POST /api/auth/oauth/code                          用 state token 换授权 code
//   ④ GET  <平台 /edu-sso/ava/sso?uuid=...&code=...>       平台换取登录态（写 token Cookie）
// 拿到平台 token 后交给 PlatformClient.adoptToken，和 App 其它登录方式一致。

const YNWS = "https://www.ynwsjy.cn";
const UA =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
  "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

function headers(extra = {}) {
  return {
    "User-Agent": UA,
    Referer: "https://www.ynwsjy.cn/",
    Origin: "https://www.ynwsjy.cn",
    ...extra,
  };
}

function unescapeHtmlUrl(raw) {
  try {
    return JSON.parse(`"${raw}"`);
  } catch {
    return raw.replace(/\\\//g, "/").replace(/\\u0026/g, "&");
  }
}

/** 从平台 SSO 入口页取出 OAuth 参数（client_id / redirect_uri / scope / state） */
export async function ssoStart(platformBase) {
  const res = await fetch(`${platformBase}/edu-sso/ava/login`, {
    headers: { "User-Agent": UA },
  });
  const html = await res.text();
  const m = html.match(/window\.location\.href\s*=\s*"([^"]+)"/);
  if (!m) throw new Error("无法获取州教育云授权地址");
  const authorizeUrl = unescapeHtmlUrl(m[1]);
  const u = new URL(authorizeUrl);
  return {
    authorizeUrl,
    clientId: u.searchParams.get("client_id") || "",
    redirectUri: u.searchParams.get("redirect_uri") || "",
    scope: u.searchParams.get("scope") || "SCOPE",
    state: u.searchParams.get("state") || "",
  };
}

/** 发送短信验证码 */
export async function ssoSendSms(mobile) {
  if (!/^1[3-9]\d{9}$/.test(mobile)) throw new Error("手机号格式不正确");
  const res = await fetch(
    `${YNWS}/api/auth/sms/loginShortNote?mobile=${encodeURIComponent(mobile)}`,
    { headers: headers() },
  );
  const data = await res.json().catch(() => ({}));
  if (data.code !== 0) throw new Error(data.message || "发送验证码失败");
  return true;
}

/**
 * 手机号 + 验证码登录，返回平台 JWT。
 * @returns {Promise<{jwt: string, name?: string}>}
 */
export async function ssoSmsLogin({ platformBase, mobile, code }) {
  if (!/^1[3-9]\d{9}$/.test(mobile)) throw new Error("手机号格式不正确");
  if (!code || String(code).trim().length < 4) throw new Error("请输入验证码");

  const auth = await ssoStart(platformBase);

  const loginRes = await fetch(`${YNWS}/api/auth/login/smsLogin`, {
    method: "POST",
    headers: headers({ "Content-Type": "application/json" }),
    body: JSON.stringify({ username: mobile, code: String(code).trim(), client: 1, type: 2 }),
  });
  const login = await loginRes.json().catch(() => ({}));
  if (login.code !== 0 || !login.loginUser?.token) {
    throw new Error(login.message || "手机号或验证码错误");
  }
  const stateToken = login.loginUser.token;

  const oauthRes = await fetch(`${YNWS}/api/auth/oauth/code`, {
    method: "POST",
    headers: headers({
      "Content-Type": "application/x-www-form-urlencoded",
      Authorization: stateToken,
    }),
    body: new URLSearchParams({
      client_id: auth.clientId,
      redirect_uri: auth.redirectUri,
      scope: auth.scope,
    }).toString(),
  });
  const oauth = await oauthRes.json().catch(() => ({}));
  if (oauth.code !== 0 || !oauth.data) {
    throw new Error(oauth.message || "州平台授权失败");
  }

  // 回调地址 = 平台 /edu-sso/ava/sso?uuid=...，追加 code/state
  const cb = new URL(auth.redirectUri);
  cb.searchParams.set("code", String(oauth.data));
  if (auth.state) cb.searchParams.set("state", auth.state);

  const cbRes = await fetch(cb, { headers: headers(), redirect: "manual" });
  const cookies = typeof cbRes.headers.getSetCookie === "function"
    ? cbRes.headers.getSetCookie()
    : [];
  let jwt = null;
  for (const c of cookies) {
    const m = c.match(/AVA_ALL_CONNECTION_TOKEN[^=]*=([^;]+)/);
    if (m) {
      let v = m[1];
      try {
        v = decodeURIComponent(v);
      } catch {}
      if (v.split(".").length === 3 && v.startsWith("eyJ")) jwt = v;
      break;
    }
  }
  if (!jwt) {
    let detail = "";
    try {
      const txt = await cbRes.text();
      const m = txt.match(/失败[：:]\s*([^<\s]+)/);
      if (m) detail = `：${m[1]}`;
    } catch {}
    throw new Error(`平台登录失败（未拿到凭证${detail}）`);
  }
  return { jwt, name: login.loginUser?.realName || login.loginUser?.userName || "" };
}
