# M.Getway v2.2.0

**M.Getway** یک ابزار هوشمند، سریع، کم‌حجم و بدون وابستگی برای **دور زدن VPN برای سایت‌های ایرانی (Split-Tunnel)** در ویندوز است.

## امکانات کلیدی
- **انیمیشن دائمی نئونی ۲۴ بیتی (Zero-Flicker TrueColor TUI)** با منوی تعاملی و دیالوگ تایید خروج
- **DNS موازی فوق‌سریع (۲۴ ترد همزمان)** و تشخیص خودکار کارت شبکه فیزیکی (Wi-Fi / LAN) و VPN فعال
- **اعمال خودکار هنگام اتصال VPN (Auto-Apply on VPN Connect)** از طریق Windows Task Scheduler
- **اعمال آنی Route** بلافاصله پس از افزودن دامنه جدید به `domains.json` + پاک‌سازی خودکار کش DNS ویندوز
- **داشبورد تست سلامت (Quick Health Check):** نمایش IP عمومی و بررسی مسیر ۶ سایت کلیدی (`DIRECT` در برابر `VIA VPN`)
- **بروزرسانی آنلاین از GitHub** و **پشتیبان‌گیری یک‌کلیکه** از `domains.json`

## فایل‌های پروژه

| فایل | توضیح |
|---|---|
| `M.Getway-Setup.exe` | **فایل نصبی تک‌فایله و مستقل (۱۳۸ کیلوبایت)** با ظاهر نئونی هماهنگ، نصب در Program Files، میانبر دسکتاپ/استارت و Uninstaller رسمی ویندوز |
| `M.Getway.exe` | فایل اجرایی اصلی با دسترسی خودکار Administrator (UAC) و آیکون اختصاصی |
| `M.Getway.ps1` | موتور اصلی PowerShell با رابط کاربری رنگی (24-bit TrueColor)، انیمیشن و DNS موازی |
| `domains.json` | لیست ساختاریافته و دسته‌بندی‌شده سایت‌های ایرانی، دامنه‌های دلخواه و تنظیمات |
| `src/` | سورس کد C# لانچر، مانیفست UAC و اسکریپت `build.ps1` |
| `installer/` | سورس کد C# نصاب `Setup.cs` و اسکریپت `build-setup.ps1` برای ساخت مجدد `M.Getway-Setup.exe` |

## نحوه اجرا

1. به VPN خود متصل شوید (L2TP، WireGuard، OpenVPN، V2Ray TUN و...).
2. روی **`M.Getway.exe`** دابل‌کلیک کنید (به‌صورت خودکار درخواست دسترسی Administrator می‌دهد).
3. از منوی تعاملی با کلیدهای جهت‌دار (`↑` / `↓`) و `Enter` گزینه **`[1] Apply / Refresh Split-Tunnel`** را انتخاب کنید.

## اجرای خط فرمان (CLI)

می‌توانید برای اتوماسیون یا Task Scheduler مستقیماً از دستورهای زیر استفاده کنید:

```powershell
# اعمال Routeهای مستقیم
.\M.Getway.exe -Action Apply

# مشاهده وضعیت Routeهای فعال
.\M.Getway.exe -Action Status

# حذف کامل Routeهای اضافه شده
.\M.Getway.exe -Action Remove

# افزودن دامنه جدید به domains.json
.\M.Getway.exe -Action Add -Domain "example.ir"

# بروزرسانی لیست دامنه‌ها از لینک JSON ریموت
.\M.Getway.exe -Action Update -Url "https://example.com/domains.json"

# تست اینکه یک سایت مستقیم باز می‌شود یا از VPN رد می‌شود
.\M.Getway.exe -Action Test -Domain "digikala.com"
```

## بیلد مجدد `M.Getway.exe`

در صورت ویرایش `src/Launcher.cs`، بدون نیاز به نصب هیچ ابزار اضافه‌ای، دستور زیر را اجرا کنید:

```powershell
.\src\build.ps1
```
