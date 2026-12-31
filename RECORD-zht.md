# Pantum M6700DW 經 CUPS 列印：調查紀錄

日期：2026-12-18（2026-12-31 更新：Debian 安裝成功、雙面長短邊對調）
環境：FreeBSD 15.2（dell-fbsd）、CUPS 2.4.20；2026-12-31 另於 Debian 成功安裝列印。printer 192.168.1.201（IPP `ipp://192.168.1.201:631/ipp/print`）
結果：**成功**。Queue `pantum` 經 custom backend `pantumipp` 正常列印（autotray，A4，灰階，約 13 秒一頁）。手動入紙經 IPP 無法選用（見下）。

## 問題

部機聲稱支援 Mopria，但 CUPS 設定一直出 error，從未成功列印。

## 根源：firmware 嘅 IPP 實現有 bug

以下全部係實測結果：

1. **大量屬性查詢會斷線。** 細範圍 `Get-Printer-Attributes`（指定屬性清單）正常：型號 Pantum M6700DW Series、格式 `image/urf`、`image/pwg-raster`、`application/octet-stream`、IPP 2.0/1.1/1.0、黑白、300/600 dpi、支援雙面。但 `requested-attributes=all`、`media-col-database`、`printer-description` 一問就回 0 bytes、連線即死。CUPS IPP Everywhere（`-m everywhere`）同 cups-filters `driverless` 都靠呢啲查詢生成 PPD，所以 log 出 `Unable to create PPD: No IPP attributes`。
2. **Job 帶 `media-col` 就斷線。** `Create-Job`／`Print-Job` 入面只要有 `media-col` collection（哪怕只係 `{media-source=manual}` 一個欄位），回 0 bytes，部機卡喺 `processing` 約 60 秒先回復。CUPS 原生 ipp backend 永遠附帶 `media-col`，所以佢嘅 job 永遠俾人拒（`server-error-internal-error`，backend exit 4，queue 停）。IPP 1.1 都一樣，backend 照送 `media-col`。
3. **`media-source`／`media-type` job 屬性被拒。** 部機聲稱支援 `media-source=auto,manual,main`，但逐個值試（manual、main、auto、tray-1、manual-feed、bypass-tray）全部回 `client-error-attributes-or-values-not-supported`；`media-source-default` 直頭話 unsupported。
4. **Validate-Job 會呃人。** 上面啲組合 Validate 全部 PASS，真 Print-Job 先斷線。唔好信 Validate。

另外：mDNS／Avahi 搵唔到部機，但直接用 IP 冇問題。Print language 係 GDI（host-based），冇 PCL／PostScript，socket 送 PCL 條路唔通。

## 試過嘅嘢（成功／失敗）

| 做法 | 結果 |
|---|---|
| CUPS IPP Everywhere（`-m everywhere`）自動生成 PPD | ❌ 屬性查詢斷線，PPD 生成失敗 |
| 手動加 queue，用 Generic IPP Everywhere PPD（`drv:///cupsfilters.drv/pwgrast.ppd`） | ✅ Queue 建到，繞過自動生成 |
| 原生 ipp backend 印測試頁 | ❌ `media-col` 令 Create-Job 斷線，queue 停 |
| IPP `?version=1.1` | ❌ backend 照送 `media-col`，同樣失敗 |
| 直接 IPP Print-Job，只帶 `media`、`print-color-mode`、`sides`（PWG raster，SGray_8，600 dpi，A4） | ✅ **印到**。呢個係突破口 |
| Custom backend `pantumipp`（ipptool Print-Job，唔帶 `media-col`） | ✅ 經 CUPS queue 印到，job 正常完成 |
| Queue 預設改 A4／SGray_8／monochrome（PPD 預設 Letter／RGB） | ✅ 必要，部機係黑白機 |
| `media-source=manual` 等所有入紙來源值 | ❌ 全部被拒 |
| `media-col {media-source=manual}` | ❌ Print-Job 斷線卡 60 秒（Validate 假 PASS） |
| PWG raster header `MediaPosition=4`（`InputSlot=Manual`）／patch `ManualFeed=1` | ❌ 部機唔認（曾經 jam 紙重入後入過一次手動，無法重現） |
| PJL（`MANUALFEED=ON`）+ raster 經 socket 9100 | ❌ 完全冇反應，唔認 PJL |
| 影印用手動匣 | ✅ 正常，證明手動硬件冇壞 |
| 手動匣有紙時經 IPP 印 | ❌ 彈 `AutoInp.Tray Paper unmatched`，㩒 OK 都唔印，要拎走手動嗰張先印到 |
| 只有手動有紙、autotray 空 | ❌ 同樣彈 Paper unmatched，OK 唔印 |
| Debian 用同一套 script 安裝 | ✅ 成功列印（2026-12-31） |
| 雙面揀 Flip on Long Edge | ❌ 印出嚟係 Flip on Short Edge，長短邊對調（2026-12-31，Debian） |

## 中途發現嘅三個坑

1. **Backend 送錯檔案（自己 bug）。** CUPS 俾 backend 嘅 argv[6] 係原本 spool file（例如 PDF），filter 生成嘅 raster 經 stdin 入。初版 backend 優先讀 argv[6]，結果送咗 PDF 本身去 printer。部機原來識自己 render PDF，所以照印到，但永遠用 autotray、唔理 InputSlot，搞到手動入紙調查行咗冤枉路。修正：優先讀 stdin，冇先用 spool file。
2. **Autotray 長度導紙鬆咗。** 導紙滑咗去 Letter 位，部機以為 autotray 裝 Letter 紙，job 要 A4 就彈 `AutoInp.Tray Paper unmatched`（IPP `media-default` 報 Letter 都係同一原因）。調返 A4 位之後消失。呢個訊息再出現，先查導紙。
3. **雙面長短邊對調（2026-12-31，Debian）。** 揀 Flip on Long Edge，印出嚟係 Flip on Short Edge。CUPS 嗰邊對應係標準嘅（`DuplexNoTumble` = long edge、`DuplexTumble` = short edge，raster header `Tumble=0/1` 亦同），backend 原本照標準送 `sides=two-sided-long-edge`，所以係 firmware 將 long／short 解反咗。修正：backend 送 IPP `sides` 之前將 long／short 對調嚟補償；raster 本身已經按用戶選擇 render，唔使改。**呢個修正未經實機驗證**（FreeBSD 機當日熄咗），下次開機要印雙面測試頁確認；如果對調後仍然唔啱，下一步係 patch raster header 嘅 `Tumble` 欄位。

## 最後解決方法

1. Queue 用 Generic IPP Everywhere PPD，唔好用 driverless 自動生成：
   `lpadmin -p pantum -E -v pantumipp://192.168.1.201/ipp/print -m drv:///cupsfilters.drv/pwgrast.ppd`
2. 安裝 custom backend `pantumipp`（見 `pantumipp-backend.sh`）到 CUPS backend 目錄。佢做嘅嘢：
   - 讀 stdin 嘅 PWG raster（唔係 argv[6] spool file）
   - 用 ipptool 發 IPP Print-Job，只帶 `media`、`print-color-mode`、`sides`、`copies`，**絕不帶 `media-col`／`media-source`**
   - 輪詢 job 狀態到完成；CUPS 取消時同步取消 printer job
   - PageSize 對應 IPP media keyword；Duplex 對應 sides；color 對應 auto
3. Queue 預設：`PageSize=A4`、`PwgRasterDocumentType=SGray_8`、`print-color-mode-default=monochrome`，然後 `cupsenable` + `cupsaccept`。
4. 一鍵重做：`sh setup-pantum.sh [printer-ip] [queue-name]`（root 執行，FreeBSD／Linux 通用，`--dry-run` 可預覽）。

## 用法同注意事項

- FreeBSD 印嘢用 `/usr/local/bin/lp -d pantum 檔案`。`/usr/bin/lp` 係 base system lpr，唔識 CUPS queue。
- **手動入紙經 IPP 用唔到**，係 firmware 限制，唔係設定問題。手動匣有紙會 block 住 IPP job，印之前拎走。手動入紙只可以用喺影印或 Pantum 自己 driver。
- 雙面、份數、紙張大細（A4/A5/A6/Letter/Legal/信封）經 backend 處理。雙面長短邊經 backend 對調補償 firmware 嘅反轉，待實機驗證（見上）。
- Printer 轉 IP 嘅話，改 queue URI：`lpadmin -p pantum -v pantumipp://新IP/ipp/print`。
- 未搞：掃描（eSCL／SANE）、set 做系統預設 printer（`lpadmin -d pantum`）。

## 檔案

- `pantumipp-backend.sh` — custom backend 原稿（FreeBSD／Linux 通用，自動搵 ipptool）
- `setup-pantum.sh` — 一鍵安裝 script（root，FreeBSD／Linux）
- `RECORD-zht.md` — 本紀錄（中文）
- `RECORD-en.md` — 本紀錄（英文譯本，內容結構一致）
