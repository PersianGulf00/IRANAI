# بررسی کامل سورس «سورس هوش مصنوعی» در Google Drive

تاریخ بررسی: ۲۰۲۶-۱۲-۰۹ · بررسی‌کننده: Agent Mode (Arena.ai)

---

## ۱) شناسنامه فایل

| مورد | مقدار |
|---|---|
| مسیر در درایو | `My Drive / سورس هوش مصنوعی / open-webui-main.zip` |
| حجم فایل | ۲۲٬۱۸۵٬۸۶۹ بایت (۲۱٫۲ مگابایت) |
| تعداد ورودی‌های زیپ | ۵٬۸۲۱ فایل/پوشه |
| حجم استخراج‌شده | ۷۶ مگابایت (۶۶٫۲ مگابایت داده) |
| تاریخ تغییر در درایو | ۲۰۲۶-۱۲-۰۹ ساعت ۱۵:۳۴ UTC |
| کامنت داخل فایل زیپ | `f8e9e6cef585b4bb83029d717ac4bef47ddb2a28` |
| نسخه پروژه | **Open WebUI 0.14.0** |
| تاریخ انتشار نسخه | ۲۰۲۶-۱۲-۰۷ ساعت ۲۳:۲۳ UTC |

**تأیید اصالت:** هش کامیت داخل زیپ با GitHub بررسی شد:

- کامیت `f8e9e6ce…` واقعی است و پیام آن «Merge pull request #35136 from open-webui/dev — 0.14.0» است.
- زمان کامیت (`2026-12-07T23:23:09Z`) دقیقاً با زمان فایل‌های داخل زیپ (`2026-12-07 23:23`) می‌خواند.

نتیجه: این زیپ **یک اسنپ‌شات دست‌نخورده از شاخه main مخزن رسمی [open-webui/open-webui](https://github.com/open-webui/open-webui) در لحظه انتشار ۰.۱۴.۰** است؛ نه یک پروژه سفارشی و نه فایل دست‌کاری‌شده.

**محل باز شدن در ورک‌اسپیس:** `src/open-webui-main/` (کامل استخراج شد؛ به‌دلیل حجم، در گیت ذخیره نمی‌شود — در `.gitignore` علامت خورده و فقط به‌عنوان مرجع در ورک‌اسپیس می‌ماند).

---

## ۲) آمار کلی

| شاخص | مقدار |
|---|---|
| فایل‌های پایتون | ۳۶۰ فایل / **۱۵۴٬۳۳۶ خط** |
| فایل‌های Svelte + TS | **۲۴۴٬۴۴۸ خط** (۸۹۳ کامپوننت `.svelte`) |
| روترهای بک‌اند | ۴۲ (`backend/open_webui/routers`) |
| مدل‌های دیتابیس | ۳۹ (`backend/open_webui/models`) |
| مایگریشن‌های Alembic | **۸۵** |
| متغیرهای محیطی (env) | **۲۳۲** در `backend/open_webui/env.py` |
| زبان‌های رابط کاربری | ۶۴ زبان (از جمله `fa-IR`) |
| دیتابیس‌های برداری پشتیبانی‌شده | ۱۵ |
| موتورهای جست‌وجوی وب | ۳۴ |
| وابستگی‌های فرانت‌اند | ۱۱۱ dependency + ۲۹ devDependency |

بزرگ‌ترین فایل‌ها (نشانه‌ی تمرکز منطق):

| فایل | خطوط | نقش |
|---|---|---|
| `src/lib/components/chat/Chat.svelte` | ۷٬۲۳۴ | قلب صفحه چت |
| `backend/open_webui/utils/middleware.py` | ۷٬۱۶۸ | خط لوله پردازش پیام/مدل/ابزار/RAG |
| `backend/open_webui/tools/builtin.py` | ۵٬۲۲۶ | ابزارهای داخلی مدل |
| `backend/open_webui/config.py` | ۳٬۵۳۴ | تنظیمات پویا (PersistentConfig) |
| `backend/open_webui/routers/retrieval.py` | ۳٬۳۴۷ | موتور RAG |
| `backend/open_webui/main.py` | ۳٬۳۲۶ | ساخت اپ FastAPI و mount روترها |

---

## ۳) معماری کلی

```
┌─────────────────────────── مرورگر ────────────────────────────┐
│  SvelteKit 2 + Svelte 5 + Tailwind 4 (SPA، خروجی static)      │
│  ├─ Chat / Projects / Channels / Notes / Calendar / Tasks     │
│  ├─ Workspace (Models، Knowledge، Prompts، Tools، Skills)     │
│  ├─ Admin (Users، Settings، Analytics، Evaluations)           │
│  └─ Pyodide (اجرای پایتون سمت کلاینت) + ومّل MLS برای E2EE     │
└───────────────┬──────────────────────────────┬───────────────┘
                │ REST /api/v1/*               │ Socket.IO (WSS)
┌───────────────▼──────────────────────────────▼───────────────┐
│                     FastAPI (Python 3.11–3.12)                │
│  main.py → 42 روتر · middleware.py (هسته چت) · socket/main.py │
│  ├─ utils/: auth، RAG، tools، agents، mcp، memory، sandbox…  │
│  ├─ retrieval/: ۱۵ دیتابیس برداری + ۱۲ لودر + ۳۴ موتور جست‌وجو │
│  └─ models/: SQLAlchemy async (۳۹ مدل) + Alembic (۸۵ مایگریشن)│
└───────────────┬──────────────────────────────┬───────────────┘
                │                              │
        SQLite / Postgres              Redis (اختیاری: صف،
        (پیش‌فرض: webui.db)             سشن، WebSocket، کش)
                │
        ┌───────▼────────┐   ┌───────────────────────────┐
        │ ارائه‌دهندگان مدل │   │ ذخیره‌سازی فایل (local/S3/GCS) │
        │ Ollama، OpenAI-API│   └───────────────────────────┘
        │ سازگار، Azure، … │
        └────────────────┘
```

**پشته فنی:**

- **بک‌اند:** FastAPI 0.163، Uvicorn، Pydantic 2.13، SQLAlchemy 2 (async)، Alembic، `python-socketio`، `orjson`، Redis (اختیاری)، `httpx/aiohttp`.
- **فرانت‌اند:** SvelteKit 2.5، Svelte 5.59، Vite 5.4، Tailwind 4، TypeScript 5.5، `bits-ui`، `marked`، `i18next`.
- **ساخت:** Docker چندمرحله‌ای (Node 22 برای بیلد فرانت، `python:3.12-slim-trixie` برای اجرا)، `docker-compose.yaml` با سرویس اختیاری Ollama؛ composeهای جدا برای GPU/CUDA، AMD، OpenTelemetry، Playwright و حالت API-only.
- **دیتابیس:** پیش‌فرض SQLite (`backend/data/webui.db`)؛ Postgres توصیه‌شده برای چندکاربره؛ گزینه SQLCipher برای رمزنگاری فایل.

---

## ۴) نقشه بک‌اند (`backend/open_webui/`)

**روترها (۴۲):** `auths`, `mfa`, `users`, `groups`, `teams`, `configs`, `chats`, `folders`, `comments`, `notes`, `channels`, `activity`, `apps`, `models`, `system_model`, `knowledge`, `retrieval`, `prompts`, `tools`, `functions`, `pipelines`, `mcp`, `skills`, `memories`, `evaluations`, `tasks`, `automations`, `calendar`, `machines`, `tether`, `files`, `images`, `videos`, `audio`, `analytics`, `scim`, `ollama`, `openai`, `search`, `sessions`, `notifications`.

**لایه‌های مهم:**

- `main.py` — ساخت اپ، lifespan، mount کردن روترها (خط ۷۸۴ به بعد)، سرو کردن SPA، هدرهای امنیتی، وسط‌افزارها.
- `utils/middleware.py` — هسته‌ی پردازش چت: ساخت پرامپت، فراخوانی مدل، tool calling، RAG، فشرده‌سازی کانتکست، استریم.
- `utils/tools/builtin` — ابزارهای آماده‌ی مدل: `search_web`، `fetch_url`، `generate_image`، `generate_video`، `ask_user`، `execute_code`، `run_program`، `notify`، `timer`، مدیریت یادداشت/حافظه/چت/کانال، `delegate_task` (ساب‌ایجنت)، `grep/query` روی فایل‌های پیوست و دانش.
- `utils/tool_sandbox.py` — اجرای ابزارها در سندباکس جدا (موتور «Monty») و خواندن سورس ابزار با `ast` به‌جای `exec` در پروسه‌ی سرور.
- `utils/agents/` — اتصال به ایجنت‌های کدنویسی: `claude_code`, `codex`, `acp`, `pi` + runner/session/transport.
- `utils/mcp/` — کلاینت MCP (Model Context Protocol) و پل به ابزارهای خارجی.
- `retrieval/` — `vector/dbs` (۱۵ بک‌اند)، `loaders` (PDF، YouTube، Tavily، Mistral OCR، MinerU، PaddleOCR-VL، Datalab Marker، Microsoft Web IQ، سند خارجی)، `web` (۳۴ موتور جست‌وجو از جمله SearXNG، DuckDuckGo، Brave، Yandex، Tavily).
- `socket/` — کانال‌های realtime + `encryption.py` (پل به ومّل E2EE).
- `storage/provider.py` — انتزاع ذخیره‌سازی فایل.

**مایگریشن‌ها:** ۸۵ نسخه Alembic، از جمله بازطراحی تنظیمات به «یک ردیف per کلید» (`3ff2c63645b8_reshape_config_to_per_key_rows.py`) — یعنی تنظیمات از env به دیتابیس منتقل شده و در پنل ادمین زنده قابل تغییر است.

---

## ۵) نقشه فرانت‌اند (`src/`)

- مسیرها: `/c/[id]` (چت)، `/home`، `/folders/[folderId]` (پروژه‌ها)، `/channels/[id]`، `/notes`، `/tasks`، `/calendar`، `/teams`، `/automations`، `/playground` (completions و images)، `/admin/*`، `/settings`، `/auth`.
- کامپوننت‌ها: `chat/` (Messages، MessageInput، ModelSelector، Artifacts، ContentRenderer، FileNav، Overview)، `workspace/` (Models، Knowledge، Prompts، Tools، Skills)، `admin/` (Settings، Users، Analytics، Evaluations، Functions)، `layout/`، `channel/`، `notes/`، `tasks/`، `teams/`، `calendar/`.
- ادمین: ۲۶ صفحه تنظیمات — General، Features، Authentication، Connections، Models، Documents، WebSearch، Images، Videos، Audio، CodeExecution، Database، Pipelines، Subagents، Integrations، Interface، I18n و…
- Pyodide: `src/lib/pyodide/` + `static/pyodide` و `static/assets` (۲۱ مگابایت) برای اجرای پایتون در مرورگر.

---

## ۶) قابلیت‌ها (بر اساس CHANGELOG 0.14.0 و کد)

**گفتگو و مدل:** چت با استریم، چند تب، پیوست فایل، آرتیفکت، پاسخ‌های شاخه‌ای (fork)، نمایش مصرف کانتکست و فشرده‌سازی خودکار، پرامپت متغیردار، مدل‌های Workspace، Playground، ارزیابی پاسخ‌ها (Evaluations)، آنالیتیکس استفاده.

**دانش و RAG:** پایگاه دانش با ۱۵ دیتابیس برداری، ۱۲ لودر سند، chunking قابل تنظیم، ریرنکینگ، استناد به پاراگراف و صفحه‌ی PDF (قابلیت جدید همین نسخه)، جست‌وجوی وب با ۳۴ موتور، External Knowledge.

**ابزار و اتوماسیون:** Tools/Functions/Pipelines (پلاگین پایتون)، MCP، Skills، ساب‌ایجنت‌ها، فراخوانی برنامه‌ای ابزارها با پایتون (Programmatic Tool Calling)، تأیید ابزار (Tool Permissions: Ask/Allow)، اتوماسیون‌های زمان‌بندی‌شده با اکشن پایتون و webhook، تسک‌ها با برد و Due date، تقویم با همگام‌سازی دوطرفه CalDAV و انتشار iCal.

**همکاری:** فولدرهای پروژه‌ای (اشتراک با تیم)، کانال‌ها با **رمزنگاری سرتاسری MLS (RFC 9420)**، تیم‌ها/زیرتیم‌ها، نظرات، یادداشت‌ها (Notes)، اعلان‌ها، حافظه‌ی شخصی و حافظه‌ی پروژه.

**زیرساخت سازمانی:** RBAC و گروه‌ها، OAuth (Google/Microsoft/GitHub/OIDC/Feishu)، LDAP، MFA (TOTP)، SCIM، سشن‌های احراز هویت، audit، rate limit، هدرهای امنیتی، رخدادها (Events/Webhook).

**ماشین‌ها و ترمینال:** یکپارچگی با «Open Terminal» (نسخه ۰.۱۸+): فایل‌بابلیت روی ماشین، شل، اجرای دستور پس‌زمینه در چت، دسکتاپ ریموت، سشن‌های در حال اجرا، و دستور `owui` برای ایجنت‌های کدنویسی.

**جزئیات مهندسی قابل توجه:**
- E2EE کانال‌ها: کریت MLS به‌صورت Rust→WASM (`crypto/encryption/`) و **تأیید هش artifact در زمان بیلد** (`scripts/encryption/artifact.mjs`) — یک گام امنیت زنجیره تأمین که نسخه‌های قدیمی‌تر نداشتند.
- سندباکس ابزار با `ast` + worker جدا (به‌جای exec در پروسه اپ).
- `WEBUI_SECRET_KEY` دیگر fallback هاردکد ندارد؛ نبودنش با خطای صریح رد می‌شود.

---

## ۷) فارسی و راست‌به‌چپ

| موضوع | وضعیت |
|---|---|
| ترجمه fa-IR | **۱۰۰٪** — ۵٬۵۷۱ کلید از ۵٬۵۷۱ کلید (بدون کلید گمشده) |
| چیدمان RTL | از همین نسخه ۰.۱۴.۰ اضافه شده: سایدبار به راست می‌رود، منوها و split paneها جهت می‌گیرند، و در تنظیمات > General > Layout direction می‌شود «همیشه LTR» را تحمیل کرد |
| تاریخ | dayjs locale `fa` → تقویم **میلادی** با نام ماه‌های فارسی؛ **تقویم جلالی/هجری شمسی وجود ندارد** (نیاز به افزودن `jalaliday` یا معادل) |
| ارقام فارسی | تبدیل خودکار ارقام فارسی/عربی در ورودی اعداد دیده نشد — جای بهبود دارد |
| کیفیت ترجمه | یکدست نیست؛ مثال: `New Chat` → «گپ جدید» ولی `Chats` → «گفتگوها» (ناسازگاری اصطلاح)، `Knowledge` → «دانش» به‌جای «پایگاه دانش/دانشنامه» |

یعنی زیرساخت چندزبانه و RTL آماده است، اما برای یک محصول فارسی‌زبان، **ویرایش اصطلاح‌نامه (glossary) و QA ترجمه** لازم است؛ این کار با فایل تک‌فایلی `src/lib/i18n/locales/fa-IR/translation.json` ساده است.

---

## ۸) لایسنس — نکته‌ی مهم حقوقی

پروژه چندلایسنسه است (`LICENSE_NOTICE.md`):

- کامیت‌های قدیمی‌تر: MIT و سپس BSD-3.
- کدهای جدید: **Open WebUI License** که در بند ۴ صریحاً می‌گوید:

> تغییر، حذف یا جایگزینی برندینگ «Open WebUI» (نام، لوگو، شناسه‌های بصری) **ممنوع** است، مگر: (i) استقرارهایی با حداکثر **۵۰ کاربر نهایی** در هر بازه ۳۰ روزه، (ii) اجازه کتبی قبلی، یا (iii) لایسنس سازمانی.

پس اگر هدف، عرضه‌ی محصولی با برند خودتان (مثلاً IRANAI) برای بیش از ۵۰ کاربر است، باید یا لایسنس تجاری بگیرید یا برند Open WebUI را حفظ کنید. این را قبل از هر کار برندینگ باید روشن کنید.

---

## ۹) اجرا و استقرار

- **پیش‌نیازها:** Python 3.11 تا 3.12 (Dockerfile از 3.12 استفاده می‌کند)، Node 22 فقط برای بیلد فرانت. برای بیلد فرانت Docker، heap نود تا ۱۲ گیگ تنظیم شده (`--max-old-space-size=12288`).
- **سریع‌ترین راه:** `docker compose up -d` در ریشه پروژه (پورت ۸۰۸۰) — سرویس `ollama` هم در همان compose تعریف شده.
- **بدون داکر:** `pip install -e .` سپس `open-webui serve` یا `./start.sh` (اسکریپت‌های `start.sh` / `start_windows.bat` کلید امنیتی را خودکار می‌سازند).
- **متغیرهای کلیدی:** `WEBUI_SECRET_KEY` (الزامی)، `DATABASE_URL`، `ENABLE_SIGNUP` (پیش‌فرض `True` وقتی احراز هویت فعال است — بعد از ساخت ادمین خاموشش کنید)، `CORS_ALLOW_ORIGIN` (پیش‌فرض `*`)، `OLLAMA_BASE_URL`, `OPENAI_API_BASE_URL`, `ENABLE_MFA`, `FORWARDED_ALLOW_IPS`, `DO_NOT_TRACK`/`SCARF_NO_ANALYTICS`.
- **تولید:** Postgres + (اختیاری) pgvector، Redis برای WebSocket/کش/صف، reverse proxy با TLS، و در صورت نیاز `docker-compose.otel.yaml` برای رصدپذیری.

---

## ۱۰) ریسک‌ها و نکات

1. **برندینگ (بدون مذاکره):** بند ۴ لایسنس.
2. **فایل‌های غول‌پیکر:** `middleware.py` با ۷٬۱۶۸ خط و `Chat.svelte` با ۷٬۲۳۴ خط — هر تغییر عمیق در جریان چت پرهزینه است؛ بهتر است همه‌چیز از راه پلاگین (Tools/Functions/Pipelines) انجام شود تا دست‌زدن به هسته.
3. **SQLite پیش‌فرض:** برای بیش از چند کاربر همزمان مناسب نیست → Postgres.
4. **سطح حمله:** اجرای کد مدل/ابزار، MCP، ترمینال روی ماشین و دسکتاپ ریموت — همه باید در استقرار واقعی محدود و مانیتور شوند (سندباکس Monty کمک می‌کند، ولی کافی نیست).
5. **به‌روزرسانی سریع:** پروژه ماهانه نسخه می‌دهد؛ فورک سنگین، هزینه‌ی merge بالا دارد → سفارشی‌سازی را لایه‌ای نگه دارید (تم/ترجمه/پلاگین/کانفیگ، نه پچ هسته).
6. **وابستگی‌های پین‌شده‌ی عجیب:** مثلاً `aiodns==3.6.1` با کامنت هشدار DNS و `aiohttp` با کامنت «آپدیت نکنید» — هنگام ارتقاع دستی مراقب باشید.

---

## ۱۱) گام بعدی پیشنهادی (یکی را انتخاب کنید)

| گزینه | کار |
|---|---|
| **A. راه‌اندازی و اتصال مدل** | اجرای نسخه ۰.۱۴.۰ در ورک‌اسپیس و وصل کردن به یک مدل (Ollama/Ollama-Cloud یا هر API سازگار با OpenAI) + ساخت کاربر ادمین |
| **B. فارسی‌سازی حرفه‌ای** | بازنویسی glossary فارسی (اصطلاح‌نامه یکدست)، افزودن تقویم جلالی و ارقام فارسی، QA چیدمان RTL |
| **C. استقرار تولیدی** | Postgres + pgvector + Redis + TLS + بکاپ، هاردنینگ (خاموش‌کردن signup، محدودکردن ابزارها)، مانیتورینگ |
| **D. بررسی عمیق یک بخش** | مثلاً RAG/دانش، کانال‌های E2EE، ابزارها و MCP، یا معماری تنظیمات و RBAC — با تحلیل خط‌به‌خط همان ماژول |

---

*منبع بررسی: `src/open-webui-main/` (اسنپ‌شات رسمی ۰.۱۴.۰). فایل اصلی: `google_drive/open-webui-main.zip`.*
