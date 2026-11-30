# Acer Nitro V15 / V16 / V16S — BIOS & EC Güç Limiti Kaldırma Rehberi

**Dil:** [English](README.md) | **Türkçe**

Acer Nitro V15, V16 ve V16S serisi dizüstü bilgisayarlarda görülen **~135 W giriş gücü limiti** ve **Hybrid Power kaynaklı batarya erimesi (battery drain)** sorununun teknik kök nedenlerini, güvenli çalışma zamanı (runtime) çözüm yöntemlerini, cihaz/BIOS uyumluluk matrisini ve kurulum adımlarını içeren kapsamlı teknik rehberdir.

> [!IMPORTANT]
> Bu projedeki çözümler **BIOS modlama veya flash işlemi yapmaz**. Standart ACPI Embedded Controller (EC) portları (`0x62` / `0x66`) üzerinden çalışma zamanında geçici bellek kaydını günceller — Windows tarafında resmi imzalı **PawnIO** sürücüsü (`LpcACPIEC.bin`) kullanılır *(ileride Linux desteği de planlanmaktadır)*. Windows'ta Zamanlanmış Görev (Task Scheduler) her açılışta ve uykudan uyanışta ayarı otomatik uygular; istendiğinde tek komutla tamamen kaldırılabilir.

---

## İçindekiler

1. [Çözdüğümüz Sorun Nedir? (Input Power Limit, Hybrid Power ve Battery Drain)](#1-çözdüğümüz-sorun-nedir-input-power-limit-hybrid-power-ve-battery-drain)
2. [Teknik Kök Nedenler ve Çözüm Yöntemleri](#2-teknik-kök-nedenler-ve-çözüm-yöntemleri)
3. [Cihaz ve BIOS Varyantları Uyumluluk Tablosu](#3-cihaz-ve-bios-varyantları-uyumluluk-tablosu)
4. [Windows Kurulum ve Yönetim (PowerShell + PawnIO)](#4-windows-kurulum-ve-yönetim-powershell--pawnio)
5. [Önemli Uyarılar ve Sorumluluk Reddi](#5-önemli-uyarılar-ve-sorumluluk-reddi)
6. [License](#6-license)

---

## 1. Çözdüğümüz Sorun Nedir? (Input Power Limit, Hybrid Power ve Battery Drain)

Birçok Acer Nitro V15, V16 ve V16S modelinde, cihaz prize takılıyken ağır oyun, render veya stres yükü altına girdiğinde donanım kapasitesi yetmesine rağmen cihazın toplam adaptör giriş gücü **~135 W** seviyesinde kilitlenir.

- **Input Power Limit (Giriş Gücü Limiti):**  
  Örneğin referans model olan `ANV16-41` (BIOS `1.04` -> `1.05`) üzerinde yapılan gerçek priz ölçümlerinde; BIOS `1.04` sürümünde 230 W adaptör ile prizden 200 W üzeri güç çekilebilmesine rağmen, BIOS `1.05` sonrasında aynı donanımla prizden yalnızca ~138 W (orijinal adaptör) / ~143 W (230 W adaptör) çekilebildiği ve cihaza ulaşan gücün **~135 W** civarında sabitlendiği gözlemlenmiştir.
- **Hybrid Power ve Battery Drain (Batarya Erimesi):**  
  Modern CPU ve NVIDIA RTX GPU ikilisi tam yük altında birlikte 150 W–200 W+ güce ihtiyaç duyabilir. Sistem adaptörden çekebileceği gücün ~135 W ile sınırlandırıldığı durumlarda, ani kapanmaları veya aşırı performans kaybını önlemek için aradaki güç açığını **dahili bataryadan karşılar (Hybrid Power)**. Bunun sonucunda dizüstü bilgisayar **prize takılı olmasına rağmen batarya yüzdesi düşer (battery drain)** ve batarya belirli bir eşiğin altına indiğinde performans ciddi şekilde kısılır.
- **Daha Yüksek Watt Adaptör Neden Tek Başına Çözmüyor?**  
  Bu limit kutudan çıkan adaptörün watt değerinden değil, doğrudan **UEFI BIOS (DXE) ve/veya Embedded Controller (EC)** içerisindeki sabit bir yapılandırma baytından kaynaklanır. Bu nedenle 180 W, 230 W veya 330 W bir adaptör takılsa dahi ilgili bayt değişmediği sürece cihaz ~135 W tavanında kalmaya devam eder.

---

## 2. Teknik Kök Nedenler ve Çözüm Yöntemleri

Yapılan statik UEFI DXE / SMM / ACPI / EC firmware incelemeleri, Acer Nitro modellerinin tek bir üretici (ODM) tarafından üretilmediğini ve aynı model serisi içinde **Compal** ile **Quanta** olmak üzere iki ana mimarinin kullanıldığını ortaya koymuştur. Bu nedenle iki ayrı çözüm aracı bulunur:

### Neden BIOS Yaması Yapmıyoruz?
BIOS imajındaki DXE veya EC kodunu doğrudan değiştirip flashlamak, **AMD PSP** ve **Intel Boot Guard** imza doğrulamaları nedeniyle cihazın açılmamasına (**brick**) yol açabilir. Bunun yerine resmi imzalı çekirdek sürücüsü **[PawnIO](https://pawnio.eu)** ve resmi imzalı **`LpcACPIEC.bin`** modülü üzerinden ACPI EC arayüzüne (`0x62` Data / `0x66` Command-Status) güvenli yazım yapılarak limit çalışma zamanında kaldırılır.

### 2.1. `ProjectHookFix` (Compal Platformları — EC RAM `0x04`)
- **Nasıl Uygulanmış?**  
  AMD Compal tabanlı `ANV16-41`, `ANV16-42` ve `ANV16-61` modellerinde BIOS içindeki **`ProjectHookDxe`** modülü her açılışta EC RAM `0x04` adresine (`0xFC7E0804`) sabit **`0x06`** (~135 W sınırı) yazar (`mov dl, 6; mov cl, 4`). (`ANV16-41` BIOS `1.04`'te bu değer `0x0A` olarak yazılıyordu.)
- **Nasıl Aşılır?**  
  `ProjectHookFix/projecthookfix_pawnio.ps1`, `\BaseNamedObjects\Access_EC` mutex'ini alarak ACPI EC portları üzerinden `0x66 ← 0x81` (yazma komutu), `0x62 ← 0x04` (adres), `0x62 ← 0x0A` (değer) dizisini gönderir ve `0x80` komutuyla `0x0A` yazıldığını doğrular. Böylece 135 W adaptör giriş limiti anında kalkar.

### 2.2. `ACTPFix` (Quanta 8051 EC Platformları — `ACTP` / EC RAM `0x6D`)
- **Nasıl Uygulanmış?**  
  Quanta `ITE EC-V14.0` (8051 EC) kullanan hem AMD (`ANV15-41`, `ANV15-42`, `ANV15-A31`, `ANV16S-41`, `ANV16S-61`) hem de Intel (`ANV15-51`, `ANV15-52`, `ANV16-72`) modellerinde adaptör güç profili **`ACTP`** adlı bayt üzerinden yönetilir:
  - EC içi **`0x056D`**, MMIO **`0xFE70856D`** ve ACPI port `0x62/0x66` ofset **`0x6D`** aynı bellek hücresidir (`MOV DPH, #0x05`).
  - Boot sırasında **`A01ODMDxeDriver`** modülü `0xFE70856D` adresine **`0x02` (`135 W`)** değerini yazar (örneğin `ANV16S-41 / ANV16S-61` modellerinde EC başlangıçta `0x08` [230 W] değerini kursa bile, DXE sürücüsü boot sırasında bunun üzerine **`0x02` [135 W]** yazarak limiti düşürür).
  - EC polling döngüsü `EC[0x056D] != EC[0x0361]` değişimini fark ettiğinde adaptör watt tablosunu ve şarj giriş akımı sınırını otomatik olarak günceller.
  - Quanta watt kodları: `0x02 = 135 W`, **`0x07 = 180 W`**, **`0x08 = 230 W`**.
- **Nasıl Aşılır?**  
  `ACTPFix/actpfix_pawnio.ps1`, Windows `acpi.sys` SCI kesmesi yarışını (`OBF` timeout) önlemek için sıfır ayırmalı ve yüksek öncelikli C# (`PawnEcFast2`) motoru ile **ACPI Burst Mode (`0x82`/`0x83`)** kullanır:
  1. Önce `EC RAM 0x6D` değerini okur (`Before: 0x02` güvenlik kontrolü; farklı bir değer görülürse `-Force` olmadan yazmayı durdurur).
  2. Varsayılan olarak **`0x07` (`180 W`)** (veya isteğe bağlı `-TargetValue 0x08` ile **`230 W`**) yazar ve doğrulamasını yapar.

### 2.3. Özel Durumlar (Fix Gerekmeyen veya Uygulanmayan Modeller)
- **`ANV16-A31` (`ZKPf` / `ZKP2f`):** `ITE51300` EC ve `A01ODMDxeDriver` kullanır; fabrika çıkışı zaten **`ACTP = 0x07` (`180 W`)** yazar, 135 W kilidi yoktur.
- **`ANV16S-71` (`BALTIKA_L151`):** Intel Compal platformudur; DXE kilidi yoktur. EC `0xEC07` ve `0xF668/0xF669` takılan adaptör koduna (`0xF404`) göre **dinamik olarak 65–330 W** ölçeklenir (yalnızca tanınmayan adaptörde `135 W` fallback).
- **`ANV16-71` (`COMPAL_JH63T`):** Intel Compal platformudur; DXE kilidi ve `ACTP` yoktur. EC `0xEC17` açık olsa da `0xF668/0xF669` eşiği adaptör kodunu yoksayıp sabit `0x35/0x2D` (~135 W) değerine yazılmıştır. Mevcut `ProjectHookFix` / `ACTPFix` scriptleri bu modele uygulanmaz.

---

## 3. Cihaz ve BIOS Varyantları Uyumluluk Tablosu

Aşağıdaki tablo statik firmware analizi ve kullanıcı canlı test sonuçlarına göre hazırlanmıştır:

| Model / Varyant | Platform & ODM | İncelenen BIOS Dosyası / Sürüm | Tespit Edilen Güç Limiti Mekanizması | Gereken Çözüm | Canlı Test Durumu |
|---|---|---|---|---|---|
| **ANV16-41** | AMD (Phoenix Zen4) / Compal | `anv16-41_1.05_bios.bin` (`V1.05 $JH6FH`) | `ProjectHookDxe`: EC `0x04 = 0x06` (**135 W**) | **`ProjectHookFix`** (`0x04 ← 0x0A`) | **✅ Canlı test edildi (Çalışıyor)** |
| **ANV16-42** | AMD (Zen4 / Zen5) / Compal | `KH62H.bin`, `KH62K.bin` (`V1.15`) | `ProjectHookDxe`: EC `0x04 = 0x06` (**135 W**) | **`ProjectHookFix`** (`0x04 ← 0x0A`) | ⏳ Henüz canlı test yok *(Statik birebir aynı — çalışması beklenir)* |
| **ANV16-61** | AMD (Zen4 / Zen5) / Compal | `KH62H.bin`, `KH62K.bin` (`V1.15`, ikiz) | `ProjectHookDxe`: EC `0x04 = 0x06` (**135 W**) | **`ProjectHookFix`** (`0x04 ← 0x0A`) | ⏳ Henüz canlı test yok *(Statik birebir aynı — çalışması beklenir)* |
| **ANV15-41** | AMD (Rembrandt Zen3+) / Quanta | `ZYT.fd` (`V1.52 $ZYT1`, EC `ZYT $1.11`) | `A01ODMDxe` + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | **✅ Canlı test edildi (RWEverything + PawnIO, çalışıyor)** |
| **ANV15-42** | AMD (Phoenix Zen4) / Quanta | `ZYTA.fd` (`V1.26 $ZYTA`, EC `ZYTA $1.07`) | `A01ODMDxe` + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | ⏳ Henüz canlı test yok *(Statik uyumlu — çalışması beklenir)* |
| **ANV15-A31** | AMD (Rembrandt Zen3+) / Quanta | `ZKB.fd` (`V1.05 $ZKB`, EC `ZKB $1.05`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | ⏳ Henüz canlı test yok *(Statik uyumlu — çalışması beklenir)* |
| **ANV16S-41** | AMD (Zen5 / Zen4 R5 240) / Quanta | `ZPQf.fd`, `ZPQ2f.fd` (`V1.14`, EC `ZPM $1.08`) | EC `0x08` başlatsa da `A01ODMDxe` boot'ta `0x02`'ye (**135 W**) ezer | **`ACTPFix`** (`0x6D ← 0x07` veya `-TargetValue 0x08`) | ⏳ Henüz canlı test yok *(Statik uyumlu — `Before: 0x02` teyidi bekleniyor)* |
| **ANV16S-61** | AMD (Zen5 / Zen4) / Quanta | `ZPQf.fd`, `ZPQ2f.fd` (`V1.14`, ikiz) | EC `0x08` başlatsa da `A01ODMDxe` boot'ta `0x02`'ye (**135 W**) ezer | **`ACTPFix`** (`0x6D ← 0x07` veya `-TargetValue 0x08`) | ⏳ Henüz canlı test yok *(Statik uyumlu — `Before: 0x02` teyidi bekleniyor)* |
| **ANV16-A31** | AMD (Zen5 / Zen4) / Quanta (`ITE51300`) | `ZKPf.fd`, `ZKP2f.fd` (`V1.05`) | `A01ODMDxe`: **`ACTP = 0x07` (180 W)** | **Gerekmez** *(135 W kilidi yok)* | ℹ️ Fabrika çıkışı 180 W |
| **ANV15-51** | Intel (ADL / RPL-P) / Quanta | `ZYPf.fd`, `ZYQf.fd` (`V1.53`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | **✅ Canlı test edildi (Çalışıyor)** |
| **ANV15-52** | Intel (ADL / RPL-P) / Quanta | `ZYPf.fd`, `ZYQf.fd` (`V1.53`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | **✅ Canlı test edildi (Çalışıyor)** |
| **ANV16-72** | Intel (ADL / RPL-P) / Quanta | `ZPI_V1_50.fd` (`V1.50 $ZPI`, EC `ZPIA$1.03`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D ← 0x07`) | ⏳ Henüz canlı test yok *(Statik uyumlu — çalışması beklenir)* |
| **ANV16-71** | Intel (ADL-PX / RPL) / Compal | `abobios.bin` (`V1.11 $KH62T`, `COMPAL_JH63T`) | DXE kilidi yok; EC `0xF668/0xF669` sabit `53/45` (~135 W eşik) | **Mevcut scriptler uygulanmaz** | ⏳ Henüz canlı test yok *(Farklı EC mekanizması)* |
| **ANV16S-71** | Intel (ADL / RPL-P) / Compal | `abobios.bin` (`V1.06 $KH63U`, `BALTIKA_L151`) | DXE kilidi yok; adaptöre göre **65–330 W dinamik** (tanınmayanda 135 W) | **Gerekmez** *(Adaptöre göre dinamik)* | ⏳ Henüz canlı test yok *(Dinamik yapı)* |

---

## 4. Windows Kurulum ve Yönetim (PowerShell + PawnIO)

> [!NOTE]
> **Ön Koşullar:**
> 1. Aşağıdaki tüm komutlar için **PowerShell'i Yönetici olarak (Run as Administrator)** açın.
> 2. Kurulum öncesinde resmi imzalı **PawnIO** sürücüsünü [https://pawnio.eu](https://pawnio.eu) adresinden kurun.
> 3. **Klasör Yolu (Path) Notu:** Aşağıdaki kurulum komutlarında geçen `<CIKARTILAN_KLASOR_YOLU>` kısmını, bu depoyu/arşivi **bilgisayarınızda nereye çıkardıysanız oranın gerçek klasör yoluyla** değiştirin (örneğin `C:\Users\Adiniz\Downloads\AcerNitroFix`).  
>    *İpucu:* Dosya Gezgini'nde çıkardığınız klasöre girip `ProjectHookFix` veya `ACTPFix` klasörüne sağ tıklayarak **"Yol olarak kopyala" (Copy as path)** deyip PowerShell'de `cd "<yapıştırılan-yol>"` yazabilir ya da klasör içindeyken **Shift + Sağ Tık → "Terminalde aç" / "PowerShell penceresini burada aç"** seçeneğini kullanabilirsiniz.
> 4. Scriptler ilk çalıştırmada resmi `LpcACPIEC.bin` modülünü otomatik indirir; çevrimdışı kurulum için modülü veya sürüm `.zip` arşivini ilgili fix klasörüne koyabilirsiniz.

---

### 4.1. ProjectHookFix (`ProjectHookFix/`)

`ProjectHookDxe` kilidine sahip Compal modelleri (`EC RAM 0x04 <- 0x0A`) içindir.  
- **Canlı Doğrulanan:** `ANV16-41` (AMD)  
- **Çalışması Beklenen (Statik Birebir Aynı):** `ANV16-42` (AMD), `ANV16-61` (AMD)

#### Kurulum
Önce dosyaları çıkardığınız dizindeki `ProjectHookFix` klasörüne geçin (`<CIKARTILAN_KLASOR_YOLU>` yerine kendi klasör yolunuzu yazın):
```powershell
cd "<CIKARTILAN_KLASOR_YOLU>\ProjectHookFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1
```
*(Kurulum scripti dosyaları kalıcı olarak `C:\ProgramData\projecthookfix` dizinine kopyalar ve Zamanlanmış Görev oluşturur; kurulum bittikten sonra geçici çıkardığınız klasörü silebilirsiniz.)*

#### Doğrulama ve Test
Zamanlanmış görevi elle tetikleyin (varsayılan başlangıç gecikmesi 20 saniyedir; logu kontrol etmeden önce ~25 saniye bekleyin):
```powershell
Start-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"
```

Görev durumunu ve son çalışma sonucunu kontrol edin (`LastTaskResult : 0` başarılı anlamına gelir):
```powershell
Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" | Select-Object TaskName, State
Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" | Get-ScheduledTaskInfo
```

Log dosyasını okuyun (`SUCCESS: EC RAM 0x04 = 0x0A` görünmelidir):
```powershell
Get-Content "$env:ProgramData\projecthookfix\projecthookfix.log" -Tail 20
```

Windows Uygulama Olay Günlüğü (Event Log) kayıtlarını kontrol edin:
```powershell
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='ProjectHookFix'} -MaxEvents 10 | Format-List TimeCreated, Id, LevelDisplayName, Message
```

Beklemeden (0 sn gecikme ile) anında çalıştırmak için:
```powershell
$env:PROJECTHOOKFIX_DELAY = "0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\projecthookfix\projecthookfix_pawnio.ps1"
Remove-Item Env:PROJECTHOOKFIX_DELAY -ErrorAction SilentlyContinue
```

#### Devre Dışı Bırakma / Yeniden Etkinleştirme
```powershell
# Görevi silmeden geçici olarak devre dışı bırak
Disable-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"

# Yeniden etkinleştir
Enable-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"

# Mevcut durumu kontrol et (Ready veya Disabled)
(Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)").State
```

#### Tamamen Kaldırma (Uninstall)
```powershell
Unregister-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" -Confirm:$false
Remove-Item -Path "$env:ProgramData\projecthookfix" -Recurse -Force

# (İsteğe bağlı) Event Log kaynağını kaldır
powershell.exe -NoProfile -Command "Remove-EventLog -Source 'ProjectHookFix' -ErrorAction SilentlyContinue"
```

---

### 4.2. ACTPFix (`ACTPFix/`)

`ACTP` kilidine sahip Quanta 8051 EC modelleri (`EC RAM 0x6D <- 0x07`) içindir.  
- **Canlı Doğrulanan:** `ANV15-41` (AMD), `ANV15-51` (Intel), `ANV15-52` (Intel)  
- **Çalışması Beklenen (Statik Doğrulanan):** `ANV15-42` (AMD), `ANV15-A31` (AMD), `ANV16S-41` (AMD), `ANV16S-61` (AMD), `ANV16-72` (Intel)

#### Kurulum
Önce dosyaları çıkardığınız dizindeki `ACTPFix` klasörüne geçin (`<CIKARTILAN_KLASOR_YOLU>` yerine kendi klasör yolunuzu yazın):
```powershell
cd "<CIKARTILAN_KLASOR_YOLU>\ACTPFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_actpfix_task.ps1
```
*(İsteğe bağlı olarak destekleyen modellerde 230 W+ adaptörle `-TargetValue 0x08` parametresi eklenebilir. Kurulum scripti dosyaları kalıcı olarak `C:\ProgramData\actpfix` dizinine kopyalar; sonrasında geçici çıkardığınız klasörü silebilirsiniz.)*

#### Doğrulama ve Test
Zamanlanmış görevi elle tetikleyin (varsayılan görev gecikmesi 15 saniyedir; logu kontrol etmeden önce ~20 saniye bekleyin):
```powershell
Start-ScheduledTask -TaskName "ACTPFix (PawnIO)"
```

Görev durumunu ve son çalışma sonucunu kontrol edin (`LastTaskResult : 0` başarılı anlamına gelir):
```powershell
Get-ScheduledTask -TaskName "ACTPFix (PawnIO)" | Select-Object TaskName, State
Get-ScheduledTask -TaskName "ACTPFix (PawnIO)" | Get-ScheduledTaskInfo
```

Log dosyasını okuyun (`SUCCESS: EC RAM 0x6D (ACTP) = 0x07` veya `ACTP already 0x07` görünmelidir):
```powershell
Get-Content "$env:ProgramData\actpfix\actpfix.log" -Tail 20
```

Windows Uygulama Olay Günlüğü (Event Log) kayıtlarını kontrol edin:
```powershell
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='ACTPFix'} -MaxEvents 10 | Format-List TimeCreated, Id, LevelDisplayName, Message
```

Beklemeden (0 sn gecikme ile) anında çalıştırmak için:
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\actpfix\actpfix_pawnio.ps1"
```

#### Devre Dışı Bırakma / Yeniden Etkinleştirme
```powershell
# Görevi silmeden geçici olarak devre dışı bırak
Disable-ScheduledTask -TaskName "ACTPFix (PawnIO)"

# Yeniden etkinleştir
Enable-ScheduledTask -TaskName "ACTPFix (PawnIO)"

# Mevcut durumu kontrol et (Ready veya Disabled)
(Get-ScheduledTask -TaskName "ACTPFix (PawnIO)").State
```

#### Tamamen Kaldırma (Uninstall)
```powershell
Unregister-ScheduledTask -TaskName "ACTPFix (PawnIO)" -Confirm:$false
Remove-Item -Path "$env:ProgramData\actpfix" -Recurse -Force

# (İsteğe bağlı) Event Log kaynağını kaldır
powershell.exe -NoProfile -Command "Remove-EventLog -Source 'ACTPFix' -ErrorAction SilentlyContinue"
```

---

## 5. Önemli Uyarılar ve Sorumluluk Reddi

> [!WARNING]
> Lütfen bu araçları ve teknik bilgileri uygulamadan önce aşağıdaki güvenlik ve sorumluluk koşullarını dikkatle okuyunuz.

1. **Sorumluluk Reddi:**  
   Bu depoda sunulan tüm analizler, belgeler ve scriptler yalnızca araştırma ve eğitim amacıyla **"OLDUĞU GİBİ" (AS IS)** sağlanmaktadır. Embedded Controller (EC) ve güç yönetimi parametrelerine müdahale edilmesi üretici tarafından öngörülen çalışma sınırlarını değiştirebilir. Doğrudan veya dolaylı olarak ortaya çıkabilecek herhangi bir donanım arızası, VRM/adaptör hasarı, sistem kararsızlığı, veri kaybı veya garanti kapsamı sorunlarından proje yazarları ve katkıda bulunanlar kesinlikle sorumlu tutulamaz. Kullanım tamamen kullanıcının kendi sorumluluğundadır.
2. **Minimum Güç Adaptörü Gereksinimi (En Az 180 W):**  
   Giriş gücü limiti kaldırıldıktan sonra sistem yük altında 135 W değerinin üzerine çıkacaktır. Bu işlemin **en az 180 W** (tercihen cihazın VRM/DC girişiyle uyumlu orijinal veya sertifikalı 180 W / 230 W+) bir güç adaptörü ile kullanılması gereklidir. 135 W veya daha düşük kapasiteli bir adaptörle limitin açılması adaptörün aşırı ısınmasına, aşırı akım korumasına (OCP) girerek kapanmasına veya batarya boşalmasının devam etmesine neden olabilir.
3. **Batarya Şarj Olurken Sistemi Yüke Sokmayın:**  
   Batarya şarj edilirken aynı anda oyun oynamak, render almak veya sentetik stres testleri çalıştırmak; adaptörün ve anakart giriş/şarj devresinin aynı anda hem tam sistem yükünü hem de batarya şarj akımını taşımasına yol açar. Bu durum çok yüksek giriş gücü çekilmesine ve bileşenlerin aşırı ısınmasına sebep olabilir. **Sistemi ağır yüke sokmadan önce bataryanın tamamen dolmasını (veya şarj işleminin durmasını) bekleyin.**
4. **Sıcaklık Takibi ve Aktif Soğutma:**  
   Artan güç limiti; işlemci (CPU), ekran kartı (GPU), anakart güç besleme devreleri (VRM) ve güç adaptörü üzerinde ek termal yük oluşturur. Kullanım sırasında sistem sıcaklıklarını (HWiNFO vb. araçlarla CPU, GPU ve anakart sensörlerini) düzenli olarak kontrol edin ve mümkünse cihazın alt hava girişlerini rahatlatan **kaliteli bir soğutucu stant (cooling pad)** ile birlikte kullanın.

---

## 6. License

> **Note on Licensing:** Under the GNU Affero General Public License v3.0 (AGPL-3.0), all derivative works, redistributions, and network/hosted deployments must preserve copyright and attribution notices and be released under the same license. *(Note: Standard GNU GPL/AGPL licenses do not legally prohibit commercial use; if strict prohibition of all commercial projects is required, consider pairing a non-commercial code license such as PolyForm Noncommercial 1.0.0 with CC BY-NC-SA 4.0 for documentation instead.)*

```text
Acer Nitro Power Limit Unlock Guide & Scripts
Copyright (C) 2026 Contributors

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
```
