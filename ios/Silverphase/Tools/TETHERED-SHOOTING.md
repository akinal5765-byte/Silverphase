# iOS camera import · iOS 相机导入

This Debug prototype imports originals into Silverphase on iPhone or iPad,
whether arriving as you shoot or selected after shooting. Choose a film
before import. The resulting recipe is editable; reading the camera card
never modifies the original or writes changes back to the camera. Only the
latest import develops a preview; this does not save a finished copy to
the system photo library.

## USB: browse the card or receive while shooting

1. On iOS/iPadOS, open Silverphase library → **Camera Import**, and choose
   a film. Use a USB data cable and a compatible camera's photo-transfer
   mode. For the Sony α7R V, choose **Image Transfer (MTP)**. Sony's guide
   specifies card slot 1 for this mode.
2. To import existing photos, tap **Browse Camera Card**, grant external
   camera access, and wait for the camera catalog. Scroll to request the
   camera's own thumbnails, select one or more photos, and tap **Import**.
   Only selected files are downloaded, one unchanged original at a time.
   Devices without thumbnail support still show filenames. Successful
   imports are marked for this session; failed files still on the card
   stay selected for retry. Close the card view to see the latest film
   preview and open it in the editor. The browser does not read ratings
   or protection, delete from the card, or control the shutter.
3. To capture and receive automatically, tap **Start USB Receive** instead.
   Wait for the ready state before shooting on the camera. Earlier card
   contents are enumerated but not imported. Only new image files from a
   camera that reports new shots in this mode are fetched.
4. Keep the app in the foreground; closing the browser, stopping, or
   going to the background ends the USB session. The current app-library
   copy can finish before closure. Card contents remain on the camera.
   Behavior depends on camera firmware, photo-transfer mode, cable and
   power. USB does not provide remote shutter or external live view.

[Sony α7R V USB mode and slot](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP0002887823.html)

## Wi-Fi: direct passive FTP · Sony ARW only

1. Connect the phone/tablet and camera to the same trusted Wi-Fi network with
   a private IPv4 address and without client isolation. In the Debug build,
   open **Camera Import**, choose a film, tap **Start FTP Receive**, and
   allow Local Network access. Leave this screen open and unlocked.
2. Configure the camera to use plain **FTP**, passive mode, the on-screen IP
   address, port **2121**, username **silverphase**, and the current session
   password. Use the root directory. Either select existing photos for FTP transfer on the
   camera, or enable automatic original RAW transfer while shooting. The password changes each time the receiver is started.
   FTP is not encrypted. Do not use a public network or forward the port.
3. The receiver stages complete Sony **.ARW** originals (up to 256 MiB),
   checks declared RAW extents and ignores byte-identical retransmissions.
   It adds the original with its selected film and previews the latest photo.
   A camera's FTP success acknowledges the staged file, not a completed
   Silverphase preview. Failed imports remain in the inbox and are retried
   on the next FTP session; successfully imported files retain a duplicate
   receipt for seven days. USB and FTP receive cannot be active together.
4. Leaving this screen or putting Silverphase in the background stops the
   listener. It does not guarantee background transfer or locked-screen
   catch-up. SFTP, FTPS, camera hotspot modes, other RAW formats, remote
   shutter and live view are not included.

[Example camera setup: Sony α7R V FTP help](https://helpguide.sony.net/di/ftp_2230/v1/en/contents/image_transfer.html)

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
4. If the session opens but the card does not load, use Photos or Files, a
   compatible USB connection, or camera-side FTP selection. An open session
   or a successful FTP transfer does not establish wireless card support.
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
**Camera Import → Choose from Files**. USB mass storage and MTP browsing
are separate pathways.

For wireless vendor transfer, use a compatible camera utility, for example [Sony Creators’
App](https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_introduction.html)
or [Nikon SnapBridge](https://nikonimglib.com/snbr/onlinehelp/en/downloading_selected_pictures_11.html).
Select original file size/RAW if available and save or export to iOS Photos
or Files. In **Camera Import**, choose those photos from Photos or Files.
They get the selected film and the newest is previewed. This is a two-app
handoff, not automatic background ingest or direct Wi-Fi pairing.

## 真机验收

- iPhone 和 α7R V（USB 设为「影像传输（MTP）」）：打开「从相机导入」→「浏览相机卡」。核对相机显示的卡槽、缩略图和文件名，不选图时不得入库；跨数屏选择 RAW/JPEG，仅选中的原片入库，核对原片字节和最新显影预览。换相机、拔线、权限拒绝、无法下载缩略图、导入中断及重试都应可恢复；原片仍留在卡上。文件选择器另外验证 SD/外部存储。
- iPhone 和一台支持边拍边报新文件的 USB 相机：检查打开页面前的卡内照片不会导入；按快门后收到 JPEG / HEIF 及兼容 RAW。检查两次连拍、重连、权限拒绝、中途拔线、切后台和停止，不删卡内原片。
- 在支持的相机厂商应用内经 Wi‑Fi 传原片，再从「照片」或「文件」选入。检查套用胶片、预览、在编辑器打开和后续导出。厂商应用若只给缩小版，不应标为 RAW 原片。
- 用支持自动 FTP 传输的 Sony 相机，在同一个可信 Wi-Fi 上使用被动 FTP 发送 ARW。检查系统首次授权、连拍、不完整传输不入库、重复传输、后台和主动停止、重启后的待处理原片；确认成片用的是收到时的胶片配方。此列表不是机型兼容声明。
- 本机 Wi-Fi 选图：运行 `python3 ios/Silverphase/Tools/Tests/check-wifi-ptpip.py` 和
  `ios/Silverphase/Tools/Tests/check-wifi-card-browser.sh`，用 Swift 离线测试目录、缩略图、原样写入、错误不留半成品，以及只导入选中项。不连接相机。
- 本机 USB 选图逻辑：运行 `ios/Silverphase/Tools/Tests/check-usb-card-selection.sh`，验证仅显式选中的文件进入队列、顺序、失败重试和断开后的会话状态。不代替 USB 实机和缩略图测试。
- 本机协议验收：在 Mac 运行 `python3 ios/Silverphase/Tools/Tests/check-ftp-receiver.py`，监听仅限本机回环地址，以合成 TIFF 验证协议和原片字节存取，不代替 Sony ARW 实机显影。相机遥控、实时取景以及 macOS 联机均不在本 PR。
- Debug 可用 `--tethered-import-regression` 运行独立合成图检查；输出 `Documents/tethered-import-report.json`，验证原始字节、编辑配方和显影预览，不覆盖 USB 或无线实机协议。

[Apple ImageCaptureCore](https://developer.apple.com/documentation/imagecapturecore) ·
[Apple 的有线照片导入说明](https://support.apple.com/guide/iphone/iph480caa1f3/ios)

### Sony automatic connection lab (PR #34)

The Sony lab is opt-in **Debug only** (`SILVERPHASE_CAMERA_LAB_FLAGS=SILVERPHASE_SONY_CAMERA_LAB`).
It uses iOS AccessorySetupKit to authorize the selected Sony device, asks that
device to start its Wi-Fi, reads the credentials over that Bluetooth session,
then joins via the iOS Wi-Fi dialog. Credentials are neither persisted nor
logged. Only the verified Wi-Fi gateway is contacted; the lab has no IP input.
The Sony DID and supported-operation list must advertise the combined mode and
version-4 catalogue before the lab proceeds. Slot 1, selected still-image
originals only; browsing and pairing remain foreground operations. No shutter, deletion or remote settings.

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
firmware or slot 2.

**Selected-batch background test (iOS 26+; Camera Lab only).** Start an import
from the grid or detail page with a selection large enough to observe several
files. The existing top progress notice reads “Keep app open” until iOS grants
continued execution, then “Can continue in background.” Switch to another app
or lock the phone without force-quitting. Monitor the system Live Activity on
the Lock Screen or Dynamic Island: the bar includes received bytes within the
current original; the subtitle counts files committed to the local library.
Return to the library and verify the count and original sizes. Repeat once
with a cancellation from the activity, once with the camera Wi‑Fi disconnected,
and once with no selected batch. Partial files must not appear, completed
originals must remain, and idle browsing must disconnect. A system denial or
older OS falls back to foreground import. No task relaunches a camera session.
The test covers the actual link and file protection; synthetic tests cannot
establish that this phone and firmware retain their connection while locked.
See [Apple’s continued-processing API](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask).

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
Library rather than presenting a sheet. USB and FTP remain code-only experiments
for Camera Lab and are not exposed in its menus. Tap a photo to open its own page with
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

### Still-photo markers (Sony v4 Camera Lab)

Grid cards share the main gallery's format, star and key chip renderer. Only
the verified 0–5 still-photo rating and 0/1 protection values are interpreted.
Zero rating shows no star. Unknown or missing values do not set a local mark.
The same original is revalidated before reading its bytes; its marks are
written with the newly imported record in both foreground and background.
Sony protection becomes a local library lock. It prevents accidental deletion,
not editing/export; unlock from the local photo menu. Unlocking does not write
to the card, and a subsequent import never changes earlier local rows.

Sony's [Rating](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP0002925732.html)
and [Protect](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP0002887805.html)
apply to stills. The [Clip Flag](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP1002101513.html)
and Shot Mark are movie controls, not the gallery's still-photo Pick/Reject.

Protocol field cross-check: [alpha2go Sony v4 parser,
02883425](https://github.com/knallli/alpha2go/blob/02883425c9445c653b2950210187cdd1547320c2/ptpip/sonyremote.go).
Its broader nonzero protection handling is intentionally not adopted: only
0/1 was verified on the current α7R V sample.

### Internal camera archive with the App Store identity

`archive-sony-camera-candidate.sh` is a **non-Debug, unsigned preflight**
of the Wi-Fi camera work. It uses the established iOS Release archive
flow and the same app and camera extension identifiers. A normal Release
still has no Sony camera entry. This opt-in enables only the Sony camera
browser and its user-started background imports; the old USB/FTP prototype,
Camera Lab trace file and camera simulator fixtures remain Debug-only.
It includes no experimental local material overlay.

An archive with the same bundle identifier is not itself an installable
update. Before signing, the official app's matching device or distribution
profile must include [Hotspot Configuration](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.hotspotconfiguration)
and [Access Wi-Fi Information](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.wifi-info),
in addition to the established app capabilities and signing identity.
A Camera Lab profile belongs to a different identifier and cannot sign this
candidate. Do not uninstall an existing app to force installation. Validate
the signed host and extensions and test an upgrade path with a disposable
library before any public submission. This script does not change version
or build metadata, so choose a unique distribution build number separately.
