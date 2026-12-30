// 平台接口客户端：登录链路封装 + 会话与 token 管理。
//
// 设计要点
// 1. 口令在 BFF 内用 RSA(公钥) 加密后再发往平台——客户端永远不碰用户密码。
// 2. 平台 token 只存在服务端；客户端拿到的是 BFF 自己签发的 session id。
// 3. token 只有约 30 分钟寿命，401 时自动 refresh 并重试一次。

import crypto from "node:crypto";

export class PlatformClient {
  constructor({ baseUrl, guestId }) {
    this.baseUrl = baseUrl.replace(/\/$/, "");
    this.guestId = guestId;
    this.token = null;
    this.refreshToken = null;
    this.user = null;
    this.expiresAt = 0;
    // 令牌已无法续期（refresh 失败）→ 会话作废，让客户端重新登录
    this.tokenInvalid = false;
  }

  // ---------- 低层请求 ----------

  async raw(path, { method = "GET", body, headers = {}, timeoutMs = 30000 } = {}) {
    const url = `${this.baseUrl}/${path.replace(/^\//, "")}`;
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), timeoutMs);
    try {
      return await fetch(url, {
        method,
        headers: {
          ...(this.token ? { token: this.token } : {}),
          ...headers,
        },
        body,
        signal: ctrl.signal,
      });
    } finally {
      clearTimeout(timer);
    }
  }

  /**
   * JSON 请求：**必须自带续期**。
   * 之前这里直接调 raw，绕过了 withAuth，令牌 30 分钟一过期就全军覆没
   * （表现为所有教室"推流正常"变 0）。
   */
  async json(path, opts = {}) {
    if (this.token && this.isExpiring(180_000)) {
      try {
        await this.refresh();
      } catch {
        this.tokenInvalid = true;
      }
    }
    let res = await this.raw(path, opts);
    let text = await res.text();
    let body;
    try {
      body = JSON.parse(text);
    } catch {
      throw new Error(`平台返回非 JSON（${res.status}）：${text.slice(0, 120)}`);
    }
    if (body && (body.code === "-10000" || res.status === 401)) {
      try {
        await this.refresh();
      } catch (e) {
        this.tokenInvalid = true;
        throw e;
      }
      res = await this.raw(path, opts);
      text = await res.text();
      body = JSON.parse(text);
    }
    return body;
  }

  // ---------- 登录链路 ----------

  captchaUrl(captchaKey) {
    return `${this.baseUrl}/edu-user/avaWsCaptcha?captchaKey=${captchaKey}`;
  }

  async fetchCaptcha(captchaKey) {
    const res = await this.raw(`edu-user/avaWsCaptcha?captchaKey=${captchaKey}`);
    if (!res.ok) throw new Error(`取验证码失败：HTTP ${res.status}`);
    return Buffer.from(await res.arrayBuffer());
  }

  encryptPassword(pemBase64, plain) {
    const pem = `-----BEGIN PUBLIC KEY-----\n${pemBase64.match(/.{1,64}/g).join("\n")}\n-----END PUBLIC KEY-----\n`;
    return crypto
      .publicEncrypt({ key: pem, padding: crypto.constants.RSA_PKCS1_PADDING }, Buffer.from(plain, "utf8"))
      .toString("base64");
  }

  /**
   * 完整登录（三步）。
   * 实测：同一个 captchaKey 可重复使用，验证码输错可原地重试，不必刷新图片。
   */
  /**
   * 接管外部登录（州教育云 SSO）拿到的 token。
   * SSO 登录不走账号密码，token 由平台 SSO 回调下发，这里只需解析有效期与 refreshToken。
   */
  async adoptToken(token) {
    this.token = token;
    this.expiresAt = this._jwtExp(token) ?? Date.now() + 25 * 60_000;
    console.log(
      `[sso] 接管令牌 exp=${new Date(this.expiresAt).toISOString()} hasRefresh=${!!this.refreshToken}`,
    );

    const userRes = await this.json("edu-user/my/user/item");
    // 令牌无效时平台会返回 success=false，必须拒绝，否则会建出一个"空用户"会话
    if (!userRes?.success) {
      throw new Error(userRes?.message || "SSO 令牌校验失败");
    }
    const u = userRes.data || {};
    // 身份列表：区域/学校账号的 relations 决定了后续权限范围
    let relations = [];
    try {
      const rel = await this.json("edu-user/my/userRelation/item");
      const rows = Array.isArray(rel?.data) ? rel.data : rel?.data?.records || [];
      relations = rows.map((x) => ({
        schoolId: x.schoolId ?? "0",
        schoolName: x.schoolName ?? u.schoolName ?? "",
        type: x.type ?? 1,
        roleNames: x.roleNames,
      }));
    } catch {}
    if (!relations.length) {
      relations = [{ schoolId: u.schoolId ?? "0", schoolName: u.schoolName ?? "", type: 1 }];
    }
    this.user = { id: u.id, name: u.name || u.realName || "用户", relations };
    return this.user;
  }

  async login({ loginNo, password, captcha, captchaKey, identity = 1 }) {
    const form = (obj) => new URLSearchParams(obj);

    // ① 取 RSA 公钥（此调用同时校验验证码）
    const keyRes = await this.json(
      `edu-user/my/user/itemKeyForLoginSimpleV2?loginNo=${encodeURIComponent(loginNo)}` +
        `&guestId=${this.guestId}&captcha=${encodeURIComponent(captcha)}&captchaKey=${captchaKey}`,
    );
    if (!keyRes.success || !keyRes.data) {
      throw new Error(keyRes.message || "验证码校验失败");
    }

    // ② 校验账号密码，拿 ticket 与身份列表
    const step1 = await this.json("edu-user/my/user/loginSimpleV2", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: form({
        loginNo,
        password: this.encryptPassword(keyRes.data, password),
        guestId: this.guestId,
        type: String(identity),
        captcha,
        captchaKey: String(captchaKey),
      }),
    });
    if (!step1.success) throw new Error(step1.message || "账号或密码错误");

    const { ticket, userRelationList } = step1.data || {};
    if (!ticket || !userRelationList?.length) throw new Error("平台未返回可用身份");

    // ③ 换取 token
    const relation = userRelationList[0];
    const step2 = await this.json("edu-user/my/user/loginSimpleV2ForTicket", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: form({
        ticket,
        schoolId: relation.schoolId,
        type: String(relation.type ?? identity),
        guestId: this.guestId,
        loginNo,
        captcha,
        captchaKey: String(captchaKey),
      }),
    });
    if (!step2.success) throw new Error(step2.message || "换取 token 失败");

    this.token = step2.data.token;
    this.user = {
      id: step2.data.id,
      name: step2.data.name,
      relations: userRelationList,
    };
    this.expiresAt = this._jwtExp(this.token) ?? Date.now() + 25 * 60_000;
    return this.user;
  }

  _jwtExp(jwt) {
    try {
      const payload = JSON.parse(Buffer.from(jwt.split(".")[1], "base64url").toString("utf8"));
      this.refreshToken = payload.refreshToken || null;
      return payload.exp ? payload.exp * 1000 : null;
    } catch {
      return null;
    }
  }

  isExpiring(withinMs = 120_000) {
    return this.expiresAt - Date.now() < withinMs;
  }

  // ---------- 续期 ----------

  async refresh() {
    if (!this.refreshToken) throw new Error("无 refreshToken，需重新登录");
    const res = await this.json("edu-user/my/user/refreshToken", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ refreshToken: this.refreshToken }),
    });
    const next = res?.data?.token || res?.data;
    if (!res.success || typeof next !== "string") {
      throw new Error(res.message || "刷新 token 失败");
    }
    this.token = next;
    this.expiresAt = this._jwtExp(next) ?? Date.now() + 25 * 60_000;
    return this.token;
  }

  /** 带自动续期的请求：临近过期先续，401 / 凭证失效时刷新一次并重试。 */
  async withAuth(path, opts = {}) {
    if (this.token && this.isExpiring(180_000)) {
      try {
        await this.refresh();
      } catch {
        // 续期失败：标记会话失效，由上层返回 401 让客户端回登录页
        this.tokenInvalid = true;
      }
    }
    let res = await this.raw(path, opts);
    if (res.status === 401) return this._retryAfterRefresh(path, opts);
    const clone = res.clone();
    try {
      const body = await clone.json();
      if (body && body.code === "-10000") return this._retryAfterRefresh(path, opts);
      return res;
    } catch {
      return res;
    }
  }

  /** 平台响应是否表示"需要重新登录"（区别于权限不足）。 */
  static needsRelogin(body) {
    if (!body) return false;
    return body.code === "-10000" || /登录凭证失效|请重新登录/.test(body.message || "");
  }

  async _retryAfterRefresh(path, opts) {
    try {
      await this.refresh();
    } catch (e) {
      this.tokenInvalid = true;
      throw e;
    }
    return this.raw(path, opts);
  }

  // 业务层便捷方法（第 5 章已验证的取流链路）
  listRooms(schoolId, pageSize = 50) {
    return this.withAuth(`edu-live/public/recordEquipment/page?schoolId=${schoolId}&pageNum=1&pageSize=${pageSize}`);
  }

  liveStream(liveId, schoolId) {
    return this.withAuth(`edu-live/public/live/liveStream?id=${liveId}&schoolId=${schoolId}`);
  }
}
