# IRANAI

مخزن کاری IRANAI — شامل سورس کامل **Open WebUI 0.14.0** برای توسعه، فارسی‌سازی و استقرار.

## ساختار مخزن

```
.
├── docs/
│   └── open-webui-review.md   # گزارش بررسی کامل سورس (معماری، قابلیت‌ها، لایسنس، فارسی/RTL)
└── src/
    └── open-webui-main/       # سورس کامل و بازشده‌ی Open WebUI 0.14.0
        ├── backend/           # FastAPI + SQLAlchemy + Alembic (۳۶۰ فایل پایتون)
        ├── src/               # SvelteKit + Svelte 5 + Tailwind 4 (۸۹۳ کامپوننت)
        ├── static/            # assets، pyodide، swagger
        ├── crypto/            # کد MLS برای رمزنگاری سرتاسری کانال‌ها (Rust → WASM)
        ├── docker-compose*.yaml
        └── Dockerfile
```

## منشأ سورس

- فایل: `open-webui-main.zip` (از Google Drive، فولدر «سورس هوش مصنوعی»)
- کامیت: `f8e9e6cef585b4bb83029d717ac4bef47ddb2a28` — «Merge pull request #35136 from open-webui/dev» (نسخه 0.14.0)
- تاریخ انتشار: ۲۰۲۶-۱۲-۰۷ — اسنپ‌شات دست‌نخورده از شاخه `main` مخزن [open-webui/open-webui](https://github.com/open-webui/open-webui)

## اجرا

```bash
cd src/open-webui-main
docker compose up -d          # پورت 8080
# یا بدون داکر:
pip install -e . && open-webui serve
```

## لایسنس

سورس Open WebUI تحت «Open WebUI License» است و **بند ۴** آن تغییر یا حذف برندینگ را ممنوع می‌کند، مگر برای استقرارهای حداکثر ۵۰ کاربر، یا با اجازه کتبی/لایسنس سازمانی. فایل‌های `LICENSE`، `LICENSE_HISTORY` و `LICENSE_NOTICE` در `src/open-webui-main/` حفظ شده‌اند.

جزئیات کامل: [`docs/open-webui-review.md`](docs/open-webui-review.md)
