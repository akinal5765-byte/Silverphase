# Film Damage on iOS (experimental)

This branch ports the macOS film-damage renderer to an isolated iOS Debug app. The normal iOS target and all Release configurations exclude the experiment. Its private atlas is provided locally at build time; it isn't bundled by the public project or shared in Git. The lab does not replace the regular Silverphase app, and a simulator pass is not a device or App Store release check.

## Local checks

On a Mac with the project's supported Xcode and an iOS simulator:

```sh
python3 ios/Silverphase/Tools/gen-project.py --check
python3 ios/Silverphase/Tools/gen-project.py --film-damage-lab
export SILVERPHASE_LOCAL_MATERIALS=0
export SILVERPHASE_FILM_DAMAGE_ATLAS_DIR=/absolute/path/to/local/FilmDamageV06
xcodebuild -project ios/Silverphase/SilverphaseFilmDamageLab.xcodeproj \
  -scheme Silverphase -configuration Debug -destination "id=$SIMULATOR_ID" build
```

The supplied directory must contain the compatible `atlas.json` and `atlas.u8`. The build stages them only in the lab's Debug app. Test only the generated bundle with ID `com.silverphase.editor.filmdamagelab`. Launch it with `--film-damage-regression` to run Metal with synthetic fixtures and check `film-damage-report.json` in its simulator Documents folder. This checks the deterministic seed, strip seams, final-size encoding, and crop/rotation/positive-image behavior. The simulator can exercise only a bounded output fixture if OS memory headroom is unavailable; this leaves the normal export request and its phone memory gate unverified. Test `SilverphaseUITests/PhotoImportTests/testFilmDamageInspector` via scheme `SilverphaseUITests` for the Chinese and English inspector interactions. Real-device rendering at high resolutions remains a separate test.

The feature is in **Scan → Film Damage**. Dust & Fibres and Scratches are off by default. Scan Cleanliness applies only to dust and fibres, and Film Advance only to scratches. Regenerate changes the saved pattern for the current photo; preview and output retain that pattern under crop and resizing. Negative-only, Digital Intermediate and film-edge output remain unaffected.

## iOS 胶片瑕疵实验版

此分支把 macOS 的胶片瑕疵渲染移植到单独的 iOS 调试版，不会覆盖日用版；正式工程和 Release 构建均不包含实验或本地素材。按上面的命令生成实验工程，将已有、与当前版本兼容的素材目录传给构建，素材不得提交到 Git。仅在实验版运行渲染回归和中英文界面测试；模拟器结果不等于真机高分辨率验收。

入口为**扫描 → 胶片瑕疵**。灰尘与毛发、划痕默认关闭，分别显示扫描洁净度和过片方向。重新生成会给当前照片换一组可复现的分布，裁切和改变输出尺寸不会重新生成。负片直扫、数字中间片和片边输出不应用这项效果。
