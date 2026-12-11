# IRANAI

مخزن کاری IRANAI — شامل سورس کامل **Open WebUI 0.14.0** و یک نصب‌کننده‌ی همه‌کاره برای هر VPS (از جمله پنل بائوتا).

## نصب روی VPS در یک دستور

روی سرور (Ubuntu / Debian / CentOS / Rocky / Alma / Fedora — amd64 یا ARM):

```bash
curl -fsSL https://raw.githubusercontent.com/PersianGulf00/IRANAI/main/deploy/install.sh \
  | sudo bash -s -- --domain ai.example.com --email you@example.com
```

بدون دامنه: `... | sudo bash -s -- --port 8080` — با پنل بائوتا: `... | sudo bash -s -- --mode baota --domain ai.example.com`

پس از ساخت حساب ادمین، ثبت‌نام را ببندید: `sudo /opt/open-webui/install.sh lock-signup`

امکانات نصب‌کننده: حالت‌های `docker` / `native` / `baota`، HTTPS خودکار (Let's Encrypt)، Ollama همراه با مدل، PostgreSQL + pgvector، Redis، پشتیبانی GPU، آینه‌های شبکه برای ایران، سواپ خودکار روی سرورهای کم‌رم، و دستورهای روز دوم (`status`، `doctor`، `logs`، `backup`، `restore`، `upgrade`، `uninstall`).

📖 راهنمای کامل (سناریوها، بائوتا گام‌به‌گام، Hetzner/Oracle/آروان، عیب‌یابی): [`docs/install-vps.md`](docs/install-vps.md)

## نصب Ultroid روی Ubuntu (ربات سلف تلگرام)

این مخزن شامل سورس Ultroid از `Ultroid-main.zip` در `src/ultroid/` و نصب‌کنندهٔ systemd در `deploy/ultroid/` است:

```bash
curl -fsSL https://raw.githubusercontent.com/PersianGulf00/IRANAI/main/deploy/ultroid/install-ubuntu.sh -o /tmp/install-ultroid.sh
less /tmp/install-ultroid.sh  # مرور اختیاری اسکریپت
sudo bash /tmp/install-ultroid.sh
```

نصب‌کننده سورس را به‌صورت sparse از GitHub می‌گیرد، دامنه را فقط برای اطلاع می‌پرسد و DNS/HTTPS یا پورت ورودی را تغییر نمی‌دهد. برای راهنمای کامل، مقادیر لازم و نکات امنیتی: [`docs/ultroid-ubuntu.md`](docs/ultroid-ubuntu.md).

### ربات مدیریت آزمایشی رایگان

یک ربات جداگانه برای ثبت‌نام تست رایگان و مدیریت دسترسی هم آماده شده است؛ این نسخه هنوز UserBot مشتری را نصب نمی‌کند و Mini App/پرداخت ندارد. راهنما: [`docs/ultroid-manager.md`](docs/ultroid-manager.md).

## ساختار مخزن

```
.
├── deploy/
│   ├── install.sh             # نصب‌کننده‌ی تک‌فایلی Open WebUI
│   ├── env.example            # مرجع متغیرهای محیطی Open WebUI
│   ├── ultroid/               # نصب مستقل Ultroid UserBot
│   │   ├── install-ubuntu.sh  # نصب Ultroid + سرویس systemd
│   │   └── session_wizard.py  # ورود محلی برای ساخت StringSession
│   └── ultroid-manager/       # ربات Bot API برای مدیریت تست رایگان
│       ├── install-ubuntu.sh
│       └── manager_bot.py
├── docs/
│   ├── install-vps.md         # راهنمای نصب Open WebUI روی VPS و بائوتا
│   ├── open-webui-review.md   # بررسی سورس Open WebUI
│   ├── ultroid-ubuntu.md      # راهنمای نصب و امنیت Ultroid
│   └── ultroid-manager.md     # راهنمای ربات مدیریت تست
└── src/
    ├── open-webui-main/       # سورس Open WebUI 0.14.0
    │   ├── backend/           # FastAPI + SQLAlchemy + Alembic
    │   ├── src/               # SvelteKit + Svelte 5 + Tailwind 4
    │   ├── static/            # assets، pyodide، swagger
    │   └── crypto/            # کد MLS (Rust → WASM)
    └── ultroid/               # سورس Ultroid UserBot (AGPL-3.0-or-later)
        ├── assistant/
        ├── plugins/
        ├── pyUltroid/
        ├── resources/
        └── strings/
```

## منشأ سورس

- فایل: `open-webui-main.zip` (از Google Drive، فولدر «سورس هوش مصنوعی»)
- کامیت: `f8e9e6cef585b4bb83029d717ac4bef47ddb2a28` — «Merge pull request #35136 from open-webui/dev» (نسخه 0.14.0)
- تاریخ انتشار: ۲۰۲۶-۱۲-۰۷ — اسنپ‌شات دست‌نخورده از شاخه `main` مخزن [open-webui/open-webui](https://github.com/open-webui/open-webui)

## اجرای دستی (بدون نصب‌کننده)

```bash
cd src/open-webui-main
docker compose up -d          # پورت 8080
# یا بدون داکر:
pip install -e . && open-webui serve
```

## لایسنس

سورس Open WebUI تحت «Open WebUI License» است و **بند ۴** آن تغییر یا حذف برندینگ را ممنوع می‌کند، مگر برای استقرارهای حداکثر ۵۰ کاربر، یا با اجازه کتبی/لایسنس سازمانی. فایل‌های `LICENSE`، `LICENSE_HISTORY` و `LICENSE_NOTICE` در `src/open-webui-main/` حفظ شده‌اند.

جزئیات کامل: [`docs/open-webui-review.md`](docs/open-webui-review.md)
