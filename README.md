# M.Getway v3.0.0

**M.Getway** یک موتور حرفه‌ای، ماژولار و بومی ویندوز برای **دور زدن VPN برای مقصدهای ایرانی (OS-Level Split-Tunnel)** بدون پراکسی، بدون تونل دوم و بدون دست‌کاری Default Route یا DNS سیستم است.

## امکانات نسخه v3.0.0
- **معماری ماژولار ۱۰بخشی (`src/*.psm1`):** جداسازی کامل Discovery، DNS TTL Cache، Domain/Wildcard Matcher، Iran BGP Prefix Provider، Dry-Run Planner، Route Lifecycle Manager، Diagnostics/Benchmark و Self-Updater
- **محافظ IP مشترک و CDN خارجی (`warn-skip`):** جلوگیری از مسیریابی اشتباه IPهای مشترک Cloudflare / CloudFront / Fastly / Akamai برای جلوگیری از نشت VPN و افت کیفیت TLS
- **پیش‌نمایش بدون تغییر (`Dry-Run Plan`) + Rollback خودکار + قفل سراسری (`Mutex`) + نوشتن اتمیک State**
- **پشتیبانی از Prefixهای IPv4 ایران (BGP/RIR)** برای پوشش سرورهای ایرانی ثبت‌نشده در لیست دامنه‌ها
- **ابزار تشخیصی و بنچمارک واقعی:** اندازه‌گیری زمان DNS، TCP، TLS و HTTP با گزارش Median و p95 و خروجی JSON/TXT
- **آپدیت خودکار برنامه (`Self-Updater`):** بررسی `version.json` از گیتهاب، اعتبارسنجی SHA256 و ارتقای خودکار با حفظ `domains.json` کاربر
- **ظاهر نئونی ۲۴ بیتی با انیمیشن دائمی و بدون پرش (Zero-Flicker TrueColor TUI)**

## نصب و ارتقا (برای کاربران جدید و فعلی)

### روش ۱: نصب یا ارتقا با فایل نصبی تک‌فایله
فایل **`M.Getway-Setup.exe`** را از بخش [Releases گیتهاب](https://github.com/thisismohhey-dev/M.Getway/releases/latest) دانلود و اجرا کنید:
- اگر اولین بار است، در `C:\Program Files\M.Getway` نصب می‌شود و میانبر دسکتاپ/استارت و Uninstaller رسمی ویندوز می‌سازد.
- اگر نسخه قبلی (`v2.x`) را نصب دارید، به‌صورت خودکار حالت **Upgrade / Repair** را تشخیص می‌دهد و **بدون پاک کردن دامنه‌های شخصی شما (`domains.json`)** برنامه را به `v3.0.0` ارتقا می‌دهد و فایل `state.json` قدیمی را خودکار به نسخه `3.0.0` migrate می‌کند.

### روش ۲: آپدیت از داخل خود برنامه (از نسخه v3.0.0 به بعد)
- از منوی اصلی وارد **`[8] Settings, Policy & App Update`** ← **`[6] Check for M.Getway App Update`** شوید.
- یا در خط فرمان اجرا کنید:
```powershell
M.Getway.exe -Action UpdateApp
```

## دستورات خط فرمان (CLI)

```powershell
# پیش‌نمایش تغییرات بدون اعمال (Dry-Run)
M.Getway.exe -Action Plan

# اعمال یا بروزرسانی هوشمند Routeها
M.Getway.exe -Action Apply

# بازخوانی کامل DNS (نادیده گرفتن TTL Cache) و اعمال
M.Getway.exe -Action Refresh

# مشاهده وضعیت Routeهای تحت مالکیت M.Getway
M.Getway.exe -Action Status

# حذف ایمن فقط Routeهای متعلق به M.Getway (بدون دست‌کاری Routeهای ویندوز/VPN)
M.Getway.exe -Action Remove

# تست عمیق یک دامنه (DNS + TCP + TLS + HTTP + Effective Route + CDN Check)
M.Getway.exe -Action Test -Domain "digikala.com"

# اجرای بنچمارک چندمقصدی با گزارش Median/p95 و خروجی JSON و TXT
M.Getway.exe -Action Benchmark -Iterations 5

# دریافت و اعتبارسنجی لیست Prefixهای IPv4 ایران
M.Getway.exe -Action UpdatePrefixes

# بررسی و نصب آپدیت جدید M.Getway از گیتهاب
M.Getway.exe -Action UpdateApp
```

## تست خودکار و بنچمارک
```powershell
# اجرای ۱۸ سناریوی تست خودکار (کاملاً ایمن و بدون تغییر در Routeهای واقعی سیستم)
.\tests\Run-Tests.ps1

# اجرای بنچمارک تکرارشونده
.\tests\Run-Benchmark.ps1 -Iterations 5
```

## بازگشت به حالت اولیه (Rollback / Uninstall)
1. برای حذف فوری تمام Routeهای ایجادشده: `M.Getway.exe -Action Remove`
2. برای حذف کامل برنامه: از **Windows Settings → Apps → M.Getway → Uninstall** یا `Uninstall.exe` استفاده کنید (ابتدا Routeها و Task زمان‌بندی‌شده را پاک می‌کند).

## مستندات فنی
گزارش کامل بررسی فنی، علت افت کیفیت نسخه قبلی، نتایج تست‌ها و محدودیت‌های واقعی (CDN، DNS و IPv6) در [docs/TECHNICAL-REPORT.md](docs/TECHNICAL-REPORT.md) موجود است.
