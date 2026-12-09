# Easily Listen Sync Worker (Cloudflare Workers + D1)

Backend đồng bộ Playlist 2 chiều giữa iPhone (nhiều máy) và Web/PWA trên laptop cá nhân.

## Triển khai 1 lần (miễn phí trên Cloudflare)

```powershell
cd C:\Users\ASUS\.gemini\antigravity\scratch\EasilyListen\sync-worker
npm install
npx wrangler login
npx wrangler d1 create easily-listen-sync
```

1. Copy `database_id` từ output của `wrangler d1 create` vào `sync-worker/wrangler.jsonc`.
2. Tạo bảng D1, đặt `SYNC_TOKEN` bí mật, và deploy:

```powershell
npm run migrate:remote
npx wrangler secret put SYNC_TOKEN
npm run deploy
```

3. Lấy URL dạng `https://easily-listen-sync.<subdomain>.workers.dev` + `SYNC_TOKEN` để nhập vào mục **Đồng bộ** trên iPhone (tab Playlist) và trên Web PWA.
