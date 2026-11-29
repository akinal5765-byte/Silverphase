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
a standard PTP/IP session on its local Wi-Fi. Compatibility with the α7R V
and its current firmware has not been tested.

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
4. If the camera refuses the session, use USB card browsing or camera-side
   FTP selection. FTP success does not establish wireless card support.
   Keep the app in the foreground and reconnect after an interruption.

Before claiming model support, record the firmware, verify a real catalogue
and thumbnail, then compare one downloaded ARW with the original copied from
the card (byte count and SHA-256). Also test an interrupted download and
reconnect. No source photo or personal log belongs in the repository.

[Sony α7R V connection guide](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP1000430997.html) ·
[CIPA PTP/IP specification](https://www.cipa.jp/std/documents/e/DC-X005.pdf) ·
[ZENCHE PTP/IP reference](https://github.com/Tauber01/ZENCHE/blob/main/docs/PTPIP_PROTOCOL.md) ·
[SonyPhotoTransfer](https://github.com/Morning-Sea/SonyPhotoTransfer)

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
