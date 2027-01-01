# Camera FTP receive / 相机 FTP 接收

Draft reference snapshot. Not compiled or exposed by Silverphase. The receiver, ARW integrity helper and existing fixtures are preserved unchanged. No listener, Bonjour service or menu is installed in the app. Restore only in a separate test target when resuming validation on a trusted private network.

[Historical combined UI (read-only reference)](https://github.com/akinal5765-byte/Silverphase/blob/e8021f4c8940e1c34f5d037101abda7e4be0b9a8/ios/Silverphase/Sources/MobileTetherCapture.swift). The following notes describe that historical build, not a menu available in current builds.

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

