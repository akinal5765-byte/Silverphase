# iOS Wi-Fi camera import · iOS 无线相机导入

This prototype browses and imports selected camera originals over Wi-Fi without modifying the camera card.

## Wi-Fi direct card browsing: experimental, read-only

This is different from FTP. Use it only with a compatible camera that offers
a standard PTP/IP session on its local Wi-Fi. Direct card browsing on the α7R V is not verified: the manual-IP test
opened a PTP/IP session but failed at the first storage-list operation.

1. Enable the camera's documented smartphone transfer connection. On a
   Sony α7R V with compatible firmware, choose **Connect only via Wi-Fi**.
   In iOS Settings, join the camera's Wi-Fi using the camera's instructions.
   Do not disable camera authentication.
2. Open **Camera Import → Browse Camera over Wi-Fi**, enter the camera's IPv4
   address (for a camera-hosted network, check the Router field in iOS Wi-Fi
   details), and allow iOS Local Network access. This build does not scan the
   network, manage Bluetooth pairing, or automatically join an access point.
3. On a compatible connection, browse thumbnails and select originals.
   The app only requests original files for the explicit selection. It does
   not read or sync ratings or protection, change camera settings, delete
   card files, trigger the shutter, or display live view.
4. If the session opens but the card does not load, use Photos or Files.
   An open session alone does not establish wireless card support.
   Keep the app in the foreground and reconnect after an interruption.

Before claiming model support, record the firmware, verify a real catalogue
and thumbnail, then compare one downloaded ARW with the original copied from
the card (byte count and SHA-256). Also test an interrupted download and
reconnect. No source photo or personal log belongs in the repository.

[Sony α7R V connection guide](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP1000430997.html) ·
[CIPA PTP/IP specification](https://www.cipa.jp/std/documents/e/DC-X005.pdf) ·
[ZENCHE PTP/IP reference](https://github.com/Tauber01/ZENCHE/blob/main/docs/PTPIP_PROTOCOL.md) ·
[SonyPhotoTransfer](https://github.com/Morning-Sea/SonyPhotoTransfer)

## α7R V wireless comparison · α7R V 无线对照

### 中文

- **已观察到：** 同一台 α7R V 用 ImageBridge 首次连接和重连都成功。iOS
  显示加入相机自身 Wi-Fi 的提示，应用诊断出现 PTP/IP；用户观察到约
  16 MB/s，切到后台仍在传。这不是持续后台、锁屏或所有机型的保证。
  诊断文字没有确认具体索尼命令，原始 ARW 字节尚未对照。
- **权限与连接分开看：** 截图中的「查找附近设备」是 iOS 本地网络授权，
  不是蓝牙权限。加入相机热点是另一项系统操作。索尼明确说明 Creators’ App 用蓝牙建立
  导入用的 Wi-Fi，但没有公开这一步的设备专用交互。能发现相机、能入网、
  能开会话、能读取卡，是四个不同的结果。
- **Silverphase 状态：** 当前 Debug 入口从用户提供的 IP 开始，不发现或配对
  蓝牙设备，也不代用户加入热点。实测卡在 `GetStorageIDs`，不足以区分连接
  模式差异和响应格式差异。不更改解析校验、超时或猜测厂商指令。
- **下一次验收：** 记录机身固件；首次用 App 内用户授权的连接流程，不借
  Creators’ App 打开热点。分别记录发现／配对、加入 Wi-Fi、打开会话、
  存储列表和缩略图结果。取一张已知 RAW-only 照片，比较长度与 SHA-256；
  关机再开机复测重连。不要提交照片、Wi-Fi 名称、凭据或地址。仅浏览和导入，
  不增加遥控、写回、星标或连拍状态同步。

### English

- **Observed:** On the same α7R V, ImageBridge connected and reconnected.
  iOS showed the camera hotspot join prompt, and the app mentioned PTP/IP
  in diagnostics. The tester saw roughly 16 MB/s and transfer continued
  after switching apps. This does not establish sustained background,
  locked-screen, or cross-model support. The commands and ARW byte equality
  remain unverified.
- **Separate permissions and steps:** The screenshot shows the iOS Local
  Network permission prompt, not Bluetooth permission. Joining the camera
  hotspot is another system action. Sony confirms that
  Creators’ App uses Bluetooth to establish Wi-Fi for import, but does not
  publicly document the device-specific exchange. Discovery, Wi-Fi join,
  a successful session, and a readable card are separate outcomes.
- **Silverphase status:** The current Debug flow starts at a user-supplied IP.
  It does not discover or pair Bluetooth accessories, or join their hotspots.
  The test failed at `GetStorageIDs`; this alone cannot distinguish a
  connection-mode difference from a response-format difference. Do not
  relax parsing, extend the timeout, or guess vendor commands.
- **Next hardware gate:** Record firmware. Start from user-authorized
  in-app setup without using Creators’ App to activate the hotspot.
  Record discovery/pairing, Wi-Fi join, session, storage listing, and
  thumbnails separately. Compare the length and SHA-256 of one known
  RAW-only photo against the card copy and reconnect after a power cycle.
  Keep photos, network names, credentials, and addresses out of Git.
  Keep native scope to browsing and import, without remote control,
  writeback, ratings, or burst-state synchronization.

[Sony: Importing camera images](https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_import_from_camera.html) ·
[Apple: Bluetooth permission](https://support.apple.com/zh-cn/102267) ·
[Apple: Local Network permission](https://support.apple.com/zh-cn/102229) ·
[Apple: Wi-Fi configuration](https://developer.apple.com/documentation/networkextension/wi-fi-configuration) ·
[ImageBridge compatibility](https://imcfix.com/imagebridge/support.html)

## Photos and Files: card reader, external storage, or vendor handoff

If iOS exposes an SD card reader, external storage, or the camera's USB
mass storage in Files, browse to the originals there and use
**+ → Import from Files**. This is system file access, not direct camera browsing.

For wireless vendor transfer, use a compatible camera utility, for example [Sony Creators’
App](https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_introduction.html)
or [Nikon SnapBridge](https://nikonimglib.com/snbr/onlinehelp/en/downloading_selected_pictures_11.html).
Select original file size/RAW if available and save or export to iOS Photos
or Files. Import them through the library’s **+** menu. This is a two-app
handoff, not automatic background ingest or direct Wi-Fi pairing.

## 真机验收

- 在支持的相机厂商应用内经 Wi‑Fi 传原片，再从「照片」或「文件」选入。检查套用胶片、预览、在编辑器打开和后续导出。厂商应用若只给缩小版，不应标为 RAW 原片。
- 本机 Wi-Fi 选图：运行 `python3 ios/Silverphase/Tools/Tests/check-wifi-ptpip.py` 和
  `ios/Silverphase/Tools/Tests/check-wifi-card-browser.sh`，用 Swift 离线测试目录、缩略图、原样写入、错误不留半成品，以及只导入选中项。不连接相机。
- Debug 可用 `--tethered-import-regression` 运行独立合成图检查；输出 `Documents/tethered-import-report.json`，验证原始字节、编辑配方和显影预览，不覆盖 USB 或无线实机协议。

[Apple 的有线照片导入说明](https://support.apple.com/guide/iphone/iph480caa1f3/ios)

### Sony automatic connection lab (PR #34)

The Sony lab is opt-in **Debug only** (`SILVERPHASE_CAMERA_LAB_FLAGS=SILVERPHASE_SONY_CAMERA_LAB`).
It uses iOS AccessorySetupKit to authorize the selected Sony device, asks that
device to start its Wi-Fi, reads the credentials over that Bluetooth session,
then joins via the iOS Wi-Fi dialog. Credentials are neither persisted nor
logged. Only the verified Wi-Fi gateway is contacted; the lab has no IP input.
The Sony DID and supported-operation list must advertise the combined mode and
version-4 catalogue before the lab proceeds. Slot 1, foreground, selected
still-image originals only. No shutter, ratings, deletion or remote settings.

Build a Debug device app with both the flag above and
`SILVERPHASE_CAMERA_LAB_DAMAGE_FLAGS=SILVERPHASE_FILM_DAMAGE_LAB`, plus
`CODE_SIGNING_ALLOWED=NO`. The second flag keeps the public film damage controls,
Metal shaders and both public atlases in the Camera Lab; the signing script
rejects missing or mismatched atlases. Then use `stage-sony-camera-lab.sh` with an existing dedicated development
profile (`com.silverphase.editor.sonycameralab`) and the two Wi-Fi capabilities
listed in `SonyCameraLab.entitlements`. The output is separately installed,
with its own library and no production camera extensions. Do not replace the
public app or put this build on TestFlight. The script refuses a production or
wildcard profile and does not make Apple account changes.

First test: on the α7R V open Smartphone Connection, then in the lab use the
Library → + → Import from Camera (Wi‑Fi) → Add Sony Camera. Report the first
stage that stalls. On success check the catalogue, import one selected ARW,
compare it with the same card file, disconnect, and test explicit reconnect.
Neither synthetic data nor a successful iPhone build establishes camera support.
Without verified real-camera support, do not broaden the feature to other
firmware, slot 2, or background use.

Interoperability reference and credit: [Saschl and Alpha GPS contributors,
commit 69155325](https://github.com/Saschl/Alpha-GPS/tree/69155325a2665e560dcf8f9352d7b26c7aa8d797),
GPL-3.0, specifically SonyWifiBootstrap, IosAccessoryPickerItems,
SonyPtpInitializer, and SonyContentCatalog. The Swift implementation uses
Apple frameworks and Silverphase's transport, not Alpha GPS's application or
closed-source ImageBridge code. [Apple Hotspot Configuration](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.hotspotconfiguration).

Duo first pass: the two reported stops were iOS network/route verification
and a later ATT error during hotspot startup. Neither confirms card access.
The lab now reads the camera's advertised Wi-Fi state before asking it to
start, reuses ready/starting hotspots, and waits for a stopping hotspot. iOS
authorization, matching association, a unique IPv4 route, and the card
session are separate. The lab removes only the hotspot configuration applied
by this process. It does not change camera power or existing pairings.

For the next physical check, copy only `Documents/SonyCameraConnection.log`
from the Camera Lab app data container with `devicectl device copy from`.
The bounded trace contains stages, counts, and error domain/code only.
It contains no camera or network identifiers, file names, or image data.

#### Reconnect and two-phone handoff checks

Run these checks on the same Sony v4 camera and card with both phones on the
same Camera Lab build. Keep other camera apps closed for the first pass.
For each successful connection require a fresh card page, a full preview and
one original matching the card. A joined hotspot alone is insufficient.

1. Add the camera on phone A. Disconnect while thumbnails are loading and tap
   Reconnect immediately. Repeat after leaving and reopening the import page.
2. Disconnect A, wait for the disconnect indicator to clear, and add the camera
   on B. Disconnect B and reconnect A. Repeat A → B → A three times without
   restarting the camera or app, forgetting the pairing or using another app.
3. Break the link while idle and again while requesting a preview. Verify that
   the browser leaves the stale catalogue, then reconnect. Cancel an iOS join
   and try again using the existing pairing.
4. Repeat with a manually joined camera network. Check the app leaves the
   existing configuration alone. If the first phone remains on the hotspot,
   record that separately from the PTP disconnect result.

Record the first failed stage from both logs, including any release timeout
or handshake retry. A release timeout is an unconfirmed handoff. The local
gate coordinates windows on a single phone and cannot release another
phone's Bluetooth or Wi-Fi connection.

The Camera Library shares the local library's native UICollectionView,
raster cells, selection gesture, photo shape and thumbnail size controls.
The small, oriented browsing rendition is not necessarily the photo's
aspect ratio. For a 160×120 (or rotated 120×160) DCF carrier, use the optional
image dimensions already present in the Sony v4 file record. Remove only centered
black padding consistent with those dimensions **and** confirmed on both
opposing edges of the decoded JPEG. Every predicted margin row is checked.
The outer cores must be neutral black; only the innermost two rows allow
limited JPEG chroma bleed at black luminance, followed by image content on
both sides. Missing metadata, inconsistent geometry
or ambiguous dark scenes preserve the complete thumbnail. This affects the
display raster only, makes no additional camera request and never crops an
imported original. It applies to square and original-ratio tiles and filmstrip seeds.

References: [DCF DC-009, thumbnail layout](https://www.jeita.or.jp/cgi-bin/standard_e/pdf.cgi?jk_n=51&jk_pdf_file=CP#page=32),
[documented Sony file-record layout and thumbnail types](https://github.com/knallli/alpha2go/blob/v0.3.0/docs/protocol.md#contents-0x923b0x923e).
The embedded thumbnail of [public α7R V ARW sample 6235](https://raw.pixls.us/getfile.php/6235/nice/Sony%20-%20ILCE-7RM5%20-%2014bit%2014bit%20compressed%20%283%3A2%29.ARW)
is 160×120 with seven black rows at each end; its 1616×1080 viewing preview has
no such padding. This is an on-disk reference, not a capture of this camera's
Wi-Fi response. To check another body without retaining images, launch the lab
with `--camera-thumbnail-diagnostics`: up to 24 distinct thumbnail records per
connection log catalogue, decoded and display dimensions plus raw rating/protect
values, **not** names, IDs, image bytes or pixel samples. No capture by default.

An original-ratio tile enters the grid only once its ratio is
known (or its thumbnail has failed), so cells don't resize during scrolling. Size and shape are
saved separately from the local library. Format (RAW, JPEG, HEIF or Other)
and capture date filters combine, and the detail filmstrip follows the same
results. A date filter excludes records without a capture date. The Sony v4 date index reads a selected camera-local day directly. Older
transports without a date index fall back to catalogue paging. An empty day
ends as an empty result, and a date-read failure offers retry.
Filters keep earlier selections; the UI reports hidden selections and
offers to clear them before import. The photo transfer remains unchanged.

The Sony lab's Import from Camera (Wi‑Fi) command pushes a full-screen Camera
Library rather than presenting a sheet. Wired camera browsing and FTP receive
are separate experiments and are not included in this build. Tap a photo to open its own page with
zoom, adjacent photos, filmstrip, file information, and explicit original
import. Viewing asks for the camera's preview rendition only. Use Select to
activate the same range gesture as the local library: start horizontally,
then drag across rows or near an edge. Appending a camera page preserves the
gesture's anchor; a reorder does not.

Camera details now use the same `DetailZoomCanvas`, `DetailFilmstrip` and
`MobilePhotoInfoPage` as the local gallery. The camera supplies thumbnails and
read-only catalogue metadata, not library file URLs. Opening and pulling the
image closed use the same grid transition, with an in-memory backdrop only.
The standalone checkmark below the top-left filename uses the grid's
selection. Leaving the viewer keeps the selection and the import action
visible without enabling range selection; tap Select to enter that mode.
The separate import toolbar icon imports that selection, never an implicit
current image. Both screens present batch counts and the result using the
standard top notification; the progress bar counts completed files, not bytes. A forward swipe at
a filtered page boundary keeps loading catalogue pages until a match or EOF.

Sony v4 catalogue rating/protection candidate values are read without writing
back. Verify their interpretation on known rated, protected and unmarked
photos before showing badges. No still-photo flag mapping is assumed.
