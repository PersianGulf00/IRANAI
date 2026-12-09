# نصب Open WebUI 0.14.0 روی هر VPS (به‌همراه پنل بائوتا)

این راهنما با اسکریپت `deploy/install.sh` کار می‌کند: یک نصب‌کننده‌ی تک‌فایلی که روی اوبونتو، دبیان، سنت‌اواس، راکی، آلمالی و فدورا (amd64 و ARM) اجرا می‌شود و سه حالت دارد:

| حالت | چه می‌کند | مناسب برای |
|---|---|---|
| `docker` (پیش‌فرض) | Docker + Compose، ایمیج رسمی، آپدیت آسان | اکثر VPSها، تمیزترین راه |
| `baota` | همان Docker، اما فقط روی `127.0.0.1` و با کانفیگ آماده‌ی Nginx پنل بائوتا | سرورهایی که با **BT Panel** مدیریت می‌شوند |
| `native` | Python venv + سرویس systemd (بدون Docker) | VPSهای بدون داکر، OpenVZ قدیمی، مصرف رم کمتر |

---

## ۱) پیش‌نیازها و انتخاب پلن

| سناریو | CPU / RAM | دیسک |
|---|---|---|
| استفاده از مدل ابری (OpenAI، OpenRouter، Groq، vLLM داخلی) | ۱ vCPU / **۲GB** | ۲۰GB |
| همان + پایگاه دانش (RAG با ایمبدینگ محلی) | ۲ vCPU / **۴GB** | ۳۰GB |
| با Ollama و مدل ۳B روی CPU | ۴ vCPU / **۸GB** | ۴۰GB |
| با Ollama و مدل ۷B روی GPU | ۴ vCPU / ۱۶GB + GPU | ۸۰GB |

- ARM64 کامل پشتیبانی می‌شود (مثلاً Oracle Cloud Free با ۴ هسته و ۲۴GB رم گزینه‌ی عالی و رایگانی است).
- روی سرورهای ۲ گیگ‌رم، نصب‌کننده خودش یک **swap دو گیگابایتی** می‌سازد تا بیلد و ایمبدینگ‌ها کم نیاورند (با `--no-swap` خاموش کنید، با `--swap 4G` بزرگ‌ترش کنید).
- سیستم‌عامل پیشنهادی: **Ubuntu 24.04 LTS** یا Debian 12.
- به یک دامنه (اختیاری ولی توصیه‌شده) برای HTTPS نیاز دارید؛ رکورد `A` را قبل از اجرا به IP سرور بدهید.

---

## ۲) نصب سریع

روی سرور، با کاربر root:

```bash
curl -fsSL https://raw.githubusercontent.com/PersianGulf00/IRANAI/main/deploy/install.sh \
  | sudo bash -s -- --domain ai.example.com --email you@example.com
```

> دامنه را حتماً با دامنه‌ی واقعی خودتان عوض کنید. اگر دامنه‌ی تستی مثل `ai.example.com` بدهید، نصب‌کننده نصب را کامل می‌کند ولی صدور SSL را رد می‌کند و دستور تکرارش را نشان می‌دهد.

بدون دامنه (دسترسی با `http://IP:8080`):

```bash
curl -fsSL https://raw.githubusercontent.com/PersianGulf00/IRANAI/main/deploy/install.sh \
  | sudo bash -s -- --port 8080
```

بعد از پایان، آدرس را باز کنید؛ **اولین حسابی که می‌سازید ادمین می‌شود**، سپس ثبت‌نام عمومی را ببندید:

```bash
sudo /opt/open-webui/install.sh lock-signup
```

> اسکریپت خودش را در `/opt/open-webui/install.sh` کپی می‌کند؛ همه‌ی کارهای روز دوم با همین فایل انجام می‌شود.

---

## ۳) سناریوهای پرکاربرد

```bash
# ۱) با Ollama و مدل کوچک، همه روی یک سرور
sudo bash install.sh --with-ollama --ollama-model qwen2.5:3b --domain ai.example.com --email you@example.com

# ۲) چندکاربره و مقیاس‌پذیر: PostgreSQL + pgvector + Redis
sudo bash install.sh --with-postgres --with-redis --domain ai.example.com --email you@example.com

# ۳) سرور GPU (NVIDIA) با ایمیج CUDA
sudo bash install.sh --gpu --with-ollama --ollama-model llama3.1:8b

# ۴) پنل بائوتا
sudo bash install.sh --mode baota --domain ai.example.com

# ۵) بدون داکر (systemd)
sudo bash install.sh --mode native --domain ai.example.com --email you@example.com

# ۶) نصب از سورس همین مخزن (فقط حالت native)
git clone https://github.com/PersianGulf00/IRANAI.git && cd IRANAI
sudo bash deploy/install.sh --mode native --from-source ./src/open-webui-main

# ۷) تست بدون تغییر چیزی
bash deploy/install.sh --dry-run -y --with-postgres --with-redis
```

---

## ۴) نصب روی پنل بائوتا (BT Panel) — گام‌به‌گام

اسکریپت وقتی پوشه‌ی `/www/server/panel` را ببیند، خودش حالت بائوتا را انتخاب می‌کند. منطق کار این است: **پنل روی ۸۰/۴۴۳ می‌ماند** و Open WebUI فقط روی `127.0.0.1:8080` گوش می‌دهد تا از بیرون قابل دسترسی نباشد.

1. **نصب پنل** (اگر نصب نیست): از سایت رسمی بائوتا نصب کنید، وارد پنل شوید و از **App Store** اپلیکیشن **Docker** را نصب کنید (پیشنهاد: نسخه‌ی رسمی خود پنل). اگر Docker را پنل نصب کرده، اسکریپت از همان استفاده می‌کند.
2. **اجرای اسکریپت:**
   ```bash
   sudo bash install.sh --mode baota --domain ai.example.com
   ```
   این کار:
   - ایمیج را می‌کشد و استک را بالا می‌آورد (فقط `127.0.0.1:8080`)
   - فایل کانفیگ آماده را در `/www/server/panel/vhost/nginx/open-webui.conf` می‌نویسد
   - Nginx پنل را reload می‌کند
3. **سایت و پروکسی معکوس در پنل:**
   - **Website → Add site** → نوع را ساده/HTML بگذارید، دامنه را وارد کنید.
   - وارد سایت شوید → **Settings → Reverse proxy** → مقصد: `http://127.0.0.1:8080`، «Send domain to backend» روشن.
   - اگر از این روش UI استفاده می‌کنید، در تنظیمات پروکسی این‌ها را هم بگذارید: `proxy_read_timeout 3600s`، `proxy_buffering off`، و `client_max_body_size 512m` — پیش‌فرض‌های پنل برای پاسخ‌های استریم و آپلود فایل کافی نیست.
4. **SSL:** در همان سایت → **SSL → Let's Encrypt** → صدور گواهی → **Force HTTPS**.
5. **فایروال پنل:** در **Security** فقط `80` و `443` باز باشد؛ `8080` را باز نکنید. (اگر عمداً می‌خواهید بدون پروکسی به پورت دسترسی داشته باشید، با `--bind 0.0.0.0 --port 8080` نصب کنید و همان پورت را در فایروال باز کنید.)
6. **به‌روزرسانی بعدی:** دکمه‌ی Reload در Nginx پنل، کانفیگ ما را حفظ می‌کند؛ فقط اگر SSL را از پنل تنظیم کردید و کانفیگ را دستی عوض کردید، دوباره `sudo bash /opt/open-webui/install.sh --mode baota --domain ...` بزنید تا فایل بازنویسی شود.

> نکته‌ی مهم: پنل بائوتا خودش Nginx را روی ۸۰/۴۴۳ اجرا می‌کند؛ به همین دلیل در این حالت اسکریپت **Nginx نصب نمی‌کند** و گواهی SSL هم از پنل گرفته می‌شود.

---

## ۵) نکات میزبان‌های محبوب

**Hetzner Cloud** — Ubuntu 24.04، پلن CX22 کافی است؛ در کنسول Hetzner → Firewalls فقط ۲۲/۸۰/۴۴۳ را باز کنید.

**Contabo** — رم زیاد و ارزان؛ کندیسک را چک کنید (پلن‌های ارزان NVMe کم دارند).

**Vultr / DigitalOcean** — بعد از ساخت سرور، Firewall گروه را روی ۸۰/۴۴۳ تنظیم کنید، وگرنه اسکریپت هم پورت را در ufw باز می‌کند ولی از بیرون بسته می‌ماند.

**Oracle Cloud (ARM, Free Tier)** — دو جا باید باز شود:
1. **Security List** در کنسول (Ingress: 80/443).
2. روی خود ماشین، ایمیج‌های Oracle قواعد iptables دارند:
   ```bash
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
   sudo netfilter-persistent save
   ```

**سرورهای داخلی (آروان، پارس‌پک، ایران‌سرور، …)** — تاخیر کم و مناسب کاربران ایرانی، ولی ممکن است به `ghcr.io`، Docker Hub یا HuggingFace دسترسی مستقیم نداشته باشید؛ از بخش بعدی (آینه‌ها) استفاده کنید. برای HTTPS هم دامنه‌ی خودتان را به IP داخلی بدهید.

---

## ۶) شبکه‌های محدود / ایران

```bash
# اگر pull از ghcr.io گیر کرد: آینه‌ی رجیستری + ایمیج از Docker Hub
sudo bash install.sh --registry-mirror https://docker.arvancloud.ir \
                     --image openwebui/open-webui:main \
                     --domain ai.example.com --email you@example.com

# اگر دانلود مدل‌های ایمبدینگ از HuggingFace کند/مسدود بود
sudo bash install.sh --hf-mirror

# حالت native: آینه‌ی pip
sudo bash install.sh --mode native --pip-mirror https://pypi.org/simple

# کاملاً آفلاین: ایمیج را جای دیگر pull و ذخیره کنید، سپس
docker save ghcr.io/open-webui/open-webui:v0.14.0 | gzip > owui.tar.gz
# روی سرور:
gunzip -c owui.tar.gz | docker load
sudo bash install.sh --image ghcr.io/open-webui/open-webui:v0.14.0
```

اسکریپت به‌طور پیش‌فرض `ANONYMIZED_TELEMETRY=False`، `DO_NOT_TRACK=True` و `ENABLE_VERSION_UPDATE_CHECK=False` می‌گذارد تا درخواست‌های اضافی به اینترنت نرود.

---

## ۷) کارهای روز دوم

```bash
sudo /opt/open-webui/install.sh status       # وضعیت، پورت، سلامت، مصرف دیسک
sudo /opt/open-webui/install.sh doctor       # تشخیص کامل: OS، رم/سواپ، داکر، پورت‌ها، DNS
sudo /opt/open-webui/install.sh logs         # لاگ زنده
sudo /opt/open-webui/install.sh backup       # بکاپ فشرده در /var/backups/open-webui
sudo /opt/open-webui/install.sh upgrade      # بکاپ + pull + ری‌استارت
sudo /opt/open-webui/install.sh upgrade --tag v0.15.0   # رفتن به نسخه‌ی مشخص
sudo /opt/open-webui/install.sh restore /var/backups/open-webui/open-webui-20261209-030000.tar.gz
sudo /opt/open-webui/install.sh lock-signup  # بستن ثبت‌نام
sudo /opt/open-webui/install.sh uninstall    # حذف سرویس‌ها (داده‌ها می‌مانند)
sudo /opt/open-webui/install.sh uninstall --purge   # حذف کامل داده‌ها
```

بکاپ خودکار روزانه (ساعت ۳ بامداد) و نگهداری ۷ نسخه‌ی آخر:

```bash
sudo crontab -e
# 0 3 * * * /opt/open-webui/install.sh backup >/var/log/openwebui-backup.log 2>&1
```

بکاپ شامل پایگاه داده (snapshot سازگار SQLite یا `pg_dump`)، فایل‌های آپلود و دیتابیس برداری است. برای بکاپ خارج از سرور، فایل‌های `/var/backups/open-webui` را با `rclone`/`restic` به فضای ابری منتقل کنید.

---

## ۸) عیب‌یابی

| نشانه | علت رایج | راه‌حل |
|---|---|---|
| `502 Bad Gateway` | کانتینر بالا نیست یا پورت مقصد غلط است | `install.sh logs` و `docker compose ps`؛ مقصد پروکسی باید `127.0.0.1:8080` باشد |
| صفحه باز می‌شود ولی پیام‌ها استریم نمی‌شوند | بافر پروکسی روشن است | `proxy_buffering off` (در کانفیگ ما هست؛ در UI بائوتا باید دستی اضافه شود) |
| هر چند ثانیه «Connecting…» / قطع‌وصل | هدرهای WebSocket منتقل نمی‌شوند | `Upgrade`/`Connection` در لوکیشن پروکسی؛ در کانفیگ تولیدی ما تنظیم شده |
| آپلود فایل بزرگ fail می‌شود | `client_max_body_size` کوچک | در Nginx/بائوتا روی `512m` بگذارید |
| لیست مدل‌ها خالی است | آدرس Ollama غلط | داکر + Ollama روی هاست: `http://host.docker.internal:11434`؛ Ollama داخل استک: `http://ollama:11434` |
| `pull access denied` یا timeout | دسترسی به ghcr.io/Docker Hub | بخش آینه‌ها؛ یا `--image openwebui/open-webui:main` (اسکریپت خودش هم پس از شکست تگ دقیق، `main`/`latest` را امتحان می‌کند) |
| کندی/فریز با RAG | رم کم برای ایمبدینگ | پلن ۴GB به بالا، یا `--with-postgres` + ایمبدینگ سبک‌تر |
| `database is locked` در SQLite | چند کاربر همزمان | مهاجرت به Postgres: `--with-postgres` (نصب تازه) یا تنظیم `DATABASE_URL` و بازگردانی بکاپ |
| خطای صدور گواهی SSL | DNS به سرور اشاره نمی‌کند یا ۸۰ بسته است | `dig +short ai.example.com`، باز بودن ۸۰، و تکرار `certbot --nginx -d ...` |
| `Failed to enable unit: Unit file docker.service does not exist` | Docker از snap یا ایمیج هاستینگ آمده و سرویس با این نام ثبت نشده | نسخه‌ی فعلی خودش دیمن را با `snap start docker` / `systemctl start docker` / `dockerd` بالا می‌آورد؛ اگر باز هم نشد: `sudo systemctl start docker` یا `sudo snap start docker` و سپس اجرای دوباره. جزئیات: `install.sh doctor` |
| `docker` هست ولی `daemon: not running` و `dockerd` نیست (`engine MISSING (docker CLI only)`) | فقط کلاینت داکر نصب شده، موتور نه | از نسخه‌ی جدید اسکریپت خودش موتور را نصب می‌کند؛ دستی هم: `sudo curl -fsSL https://get.docker.com \| sh` یا `sudo apt install docker.io containerd` |
| `curl: (35)` هنگام نصب داکر | فیلتر/DPI روی get.docker.com | نصب دستی داکر از مخزن distro (`apt install docker.io docker-compose-v2`) |
| «Less than 2 GB RAM» و توقف | رم کم برای ایمبدینگ/RAG | سواپ خودکار ساخته می‌شود؛ برای ادامه‌ی اجباری `--force` یا `--swap 4G` |
| `Failed to start dockerd` روی LXC/OpenVZ | کانتینر بدون دسترسی privileged | حالت native: `--mode native` (روی اوبونتو ۲۲.۰۴ نیاز به پایتون ۳.۱۱ دارد) یا درخواست فعال‌سازی Docker از هاستینگ |
| پرشدن دیسک | `vector_db`، `uploads`، مدل‌های Ollama | `docker system prune -af`، انتقال `--data-dir`/`--ollama-dir` به دیسک بزرگ‌تر |

---

## ۹) امنیت پس از نصب

1. `ENABLE_SIGNUP=false` (دستور `lock-signup`).
2. رمز ادمین قوی + فعال‌کردن **MFA** از تنظیمات کاربری.
3. پورت اپلیکیشن را عمومی نکنید؛ همیشه پشت Nginx/بائوتا با TLS.
4. `WEBUI_SECRET_KEY` را جایی نگه دارید (در `.env` تولید شده است) — تغییرش همه‌ی نشست‌ها را باطل می‌کند.
5. فایروال: فقط ۲۲/۸۰/۴۴۳. اگر SSH را روی ۲۲ گذاشته‌اید، ورود با کلید را جایگزین رمز کنید.
6. ابزارها و MCP را محدود کنید (Admin → Settings → Tools) — اجرای کد و اتصال به ماشین‌ها سطح حمله است.
7. به‌روزرسانی ماهانه: `install.sh backup && install.sh upgrade`.

> یادآوری لایسنس: تغییر برندینگ «Open WebUI» برای بیش از ۵۰ کاربر نیاز به اجازه‌ی کتبی/لایسنس سازمانی دارد (بند ۴ لایسنس پروژه).

---

## ۱۰) ساختار فایل‌ها روی سرور

```
/opt/open-webui/
├── install.sh          # کپی خود نصب‌کننده
├── compose.yaml        # استک تولیدی (ایمیج، پورت، ولوم‌ها)
├── .env                # کلید امنیتی، URL، دیتابیس، Redis، آینه‌ها
└── venv/               # فقط در حالت native

/var/lib/open-webui/    # دیتابیس، آپلودها، vector_db، مدل‌های Ollama
/etc/open-webui/        # فقط حالت native (env سرویس)
/etc/nginx/conf.d/open-webui.conf
/www/server/panel/vhost/nginx/open-webui.conf   # فقط بائوتا
/var/backups/open-webui/*.tar.gz
```

---

## ۱۱) مرجع سریع گزینه‌ها

```
--mode auto|docker|native|baota    --domain FQDN        --email ADDR
--tls yes|no|auto                  --port N            --bind ADDR
--data-dir PATH                    --install-dir PATH  --tag TAG
--with-ollama --ollama-model M     --ollama-dir PATH
--with-postgres                    --with-redis        --gpu
--from-source DIR                  --timezone TZ
--registry-mirror URL              --pip-mirror URL    --hf-mirror
--swap 2G                          --no-swap
--image IMAGE                      --lock-signup       --dry-run
-y/--yes                           --force
```

همه‌ی حالت‌ها را می‌توانید بدون تغییر چیزی تست کنید:

```bash
bash deploy/install.sh --dry-run -y --with-postgres --with-redis --with-ollama --domain ai.example.com --email you@example.com
```

فایل‌های تولیدی در `/tmp/open-webui-dryrun` نوشته می‌شوند و هیچ سرویسی نصب نمی‌شود.
