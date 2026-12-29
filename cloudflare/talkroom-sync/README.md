# Talkroom Cloudflare Worker + D1 自动云同步部署指南

零服务器费用，使用 Cloudflare 免费版 Worker + D1 数据库即可实现 macOS / Android 跨网络、电脑关机时也自动同步。

## 1. 登录 Cloudflare 并创建 D1 数据库

```bash
cd cloudflare/talkroom-sync
npx wrangler login
npx wrangler d1 create talkroom-sync-db
```

将终端输出的 `database_id` 填入 `wrangler.toml` 的 `REPLACE_WITH_YOUR_D1_DATABASE_ID`。

## 2. 初始化数据库表

```bash
npx wrangler d1 execute talkroom-sync-db --remote --file=./schema.sql
```

## 3. 设置私有同步令牌

生成一个强随机字符串（例如 `openssl rand -hex 24`），写入 Worker Secret：

```bash
npx wrangler secret put SYNC_TOKEN
```

## 4. 部署 Worker

```bash
npx wrangler deploy
```

部署成功后会得到类似 `https://talkroom-sync.<你的子域>.workers.dev` 的地址。
> 提示：如果在国内网络下 `workers.dev` 不稳定，可在 Cloudflare Dashboard → Workers → Triggers 中绑定你自己的自定义域名。

## 5. 在 Talkroom 中启用

打开 Talkroom → **设置 → 电脑与手机互联 → 云同步（Cloudflare Worker）**：
1. 填入 Worker 地址（如 `https://talkroom-sync.xxx.workers.dev`）；
2. 填入刚才设置的 `SYNC_TOKEN`；
3. 开启「启用自动云同步」，点击「测试连接」并「立即同步」。
