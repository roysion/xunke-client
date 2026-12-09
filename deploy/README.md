# 部署（远程访问）

目标是让手机在任何网络下都能连到 BFF。三条路，按你的条件选：

| 方案 | 需要 | 成本 | 适合 |
|---|---|---|---|
| **Tailscale**（推荐先做） | 装 Tailscale（NAS + 手机） | 免费 | 个人/小范围测试，5 分钟搞定 |
| **云服务器 + 域名** | VPS + 域名 + 备案 | 约 ¥100–300/年 + 域名 | 多人长期使用，正规交付 |
| **Cloudflare Tunnel** | 域名（可境外） | 免费 | 有域名、不想开放端口 |

## A. Tailscale（最快）

```bash
cd deploy/tailscale
cp ../.env.example .env      # 填 DEEPSEEK_KEY / IFLYTEK_* 和 TS_AUTHKEY
docker compose up -d
```

NAS 上 `tailscale status` 会给出 `100.x.y.z` 地址；手机装 Tailscale 登录同一账号后，
App 里服务器填 `http://100.x.y.z:8080`（该项目已允许明文，无需证书）。

优点：不出公网、不用域名备案、证书问题直接消失。
缺点：每台设备都要装 Tailscale，不适合给外部单位用。

## B. 云服务器 + 域名（正式）

1. 买一台轻量云（2C2G 足够，国内需备案；境外可免备案但访问慢）
2. 域名 A 记录指向服务器 IP
3. 放行 80/443

```bash
cp deploy/.env.example deploy/.env   # 填 DOMAIN 与各类密钥
cd deploy && docker compose up -d --build
```

Caddy 会自动申请 Let's Encrypt 证书并续期。之后 App 里填 `https://你的域名`，
**不需要开"允许自签证书"**。

## C. Cloudflare Tunnel

服务器上跑 `cloudflared tunnel --url http://localhost:8080`，
得到一个 `*.trycloudflare.com` 临时域名（生产需绑定自有域名）。
免费、免备案，但国内访问稳定性一般，适合应急。

## 安全提示

BFF 一旦暴露到公网，务必：

- 只开放必要端口（80/443 或 Tailscale 网段）；
- 登录接口已加频率限制（见 `src/server.mjs` 的 `loginRateLimit`）；
- 密钥只放 `.env`，不要提交到仓库；
- 定期轮换 DeepSeek / 讯飞密钥。
