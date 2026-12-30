# hp-15da1065nt-charge-limit

HP Laptop **15-da1065nt** (15-da1xxx, DMI board `8533`) için Linux'ta %80 şarj sınırı.

Bu modelde BIOS'ta Battery Care / Battery Health Manager yok ve Linux kernel'i
`charge_control_end_threshold` sunmuyor. Ama firmware'in SSDT7 tablosunda HP'nin kendi
şarj modu metotları var:

- `\_SB.WMID.GBCO()` — şarj modunu okur (argümansız, buffer byte0 = mod; `0x04` = inhibit aktif)
- `\_SB.WMID.SBCO(Int)` — şarj modunu yazar (`Arg0 & 0x0F01` maskelenir)
  - `0x0500` → EC `SBIS=1`: şarjı engelle ("Not charging")
  - `0x0000` → inhibit / hold / wake bayraklarını sıfırla (normal şarj)

Bu repo, o metotları [`acpi_call`](https://github.com/mkottman/acpi_call) üzerinden çağıran
küçük bir root daemon kurar. Politika (sadece AC bağlıyken):

- kapasite **≥ %80** → `SBCO(0x0500)` inhibit
- kapasite **≤ %60** → `SBCO(0x0000)` şarja devam
- arası → dokunma (hysteresis)

Daemon 10 saniyede bir yoklar, systemd servisi olarak çalışır ve reboot sonrası
`acpi_call` modülüyle birlikte otomatik başlar.

> Bu gerçek bir firmware `charge_control_end_threshold=80` **değil**; userspace'te
> çalışan aç/kapa inhibit politikasıdır. Linux kapalıyken çalışmaz.

## Kurulum

```bash
curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/hp-15da1065nt-charge-limit/main/install.sh | sudo bash
```

Kurulumcu şunları yapar:

1. Cihazın board `8533` olduğunu doğrular (değilse durur; zorlamak için `HP_CHARGE_LIMIT_FORCE=1`).
2. Dağıtım için `acpi_call` modülünü kurar: Debian/Ubuntu'da `acpi-call-dkms`,
   Arch Linux'ta uygun repodaki paket veya `dkms`/kernel headers ile kaynak derleme,
   ardından modülü yükler.
3. `GBCO`'yu **read-only** yoklar; mantıklı cevap (mod ≤ 6) gelmezse hiçbir şey kurmadan çıkar.
4. Daemon'ı `/usr/local/sbin/hp-charge-limit.sh`, servisi
   `/etc/systemd/system/hp-charge-limit.service`, boot yüklemesini
   `/etc/modules-load.d/acpi-call.conf` altına kurar ve servisi enabled başlatır.

Gereksinimler: Debian/Ubuntu veya Arch Linux, systemd. Arch'ta kaynak derleme yolu
`base-devel`, `dkms`, `git` ve çalışan çekirdeğe uygun headers paketini kurar.
Secure Boot açıksa DKMS modülünün MOK kaydı gerekebilir; modül yüklenemezse
kurulumcu hiçbir şey kurmadan durur.

## Doğrulama

```bash
systemctl status hp-charge-limit.service
journalctl -u hp-charge-limit.service -f
cat /sys/class/power_supply/BAT1/status   # AC + ≥%80 ise "Not charging" olmalı
cat /sys/class/power_supply/BAT1/capacity
```

## Kaldırma

```bash
curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/hp-15da1065nt-charge-limit/main/uninstall.sh | sudo bash
```

Servisi durdurur, dosyaları siler ve `SBCO(0)` ile inhibiti kaldırıp normal şarja döner.
`acpi_call` paketi yerinde kalır. Debian/Ubuntu'da isteğe bağlı olarak
`sudo apt remove acpi-call-dkms` komutuyla kaldırabilirsiniz.

## Bilinen sınırlar

- **Test edilen tek cihaz:** HP Laptop 15-da1065nt (board 8533), Debian kernel 7.3.8.
  Başka HP modellerinde `SBCO` imzası farklı olabilir (örn. 4-argüman buffer'lı varyantlar).
- **Kapalıyken koruma yok:** Linux çalışmıyorken daemon şarjı sınırlayamaz. EC inhibiti
  kapanışta tutarsa bir süre korur, tutmazsa cihaz kapalıyken %100'e şarj olabilir.
- **İnhibit = güç adaptörden:** Sistem AC'den beslenir, batarya şarj almaz ve
  (kapasiteye göre) sabit kalır; %60 altına kendi kendine çok yavaş iner.
- Bu resmi olmayan bir araçtır; HP ile bağı yoktur. EC alanlarına yazma, HP'nin kendi
  ACPI metodu üzerinden ve geri alınabilir şekilde yapılır (`SBCO(0)`).

## EN summary

Charge limiter for the HP Laptop 15-da1065nt on Linux. The firmware exposes
`\_SB.WMID.GBCO`/`SBCO` (SSDT7), but no Linux driver uses them on this board.
A small systemd daemon polls capacity every 10s and, on AC power, calls
`SBCO(0x0500)` at ≥80% (inhibit charge) and `SBCO(0)` at ≤60% (resume).
Install with the `curl | sudo bash` one-liner above; see limitations (Linux must be running).

## Lisans

MIT
