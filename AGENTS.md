# AGENTS.md

## Build

- Always build in app format (never plain hap-only):

  ```
  $env:Path = "D:\Program Files\Huawei\DevEco Studio\tools\node;" + $env:Path
  devecocli build --assemble-type assembleApp --build-mode release
  ```

- The PATH prefix is required: `node` is only available in the DevEco Studio install at `D:\Program Files\Huawei\DevEco Studio\tools\node`.
- Always build in release mode: it excludes `ets/sourceMaps.map`, shrinks `modules.abc`, and combined with `"compressNativeLibs": true` in `entry/src/main/module.json5` compresses native libs (~38 MB debug/uncompressed -> ~17 MB release/compressed). Do not drop these two settings.
- Output: `build/outputs/default/Tudoupi-default-signed.app` (plus hap artifacts).

## Post-build (persistent user rule)

- After every successful build, the user's unsigned app package cannot be uploaded as-is because of its `.app` extension. Copy the unsigned `.app` artifact (e.g. `build/outputs/default/Tudoupi-default-unsigned.app`) to a `.hap`-suffixed name that includes the current `versionName` (e.g. `Tudoupi-v0.0.6-unsigned.app.hap`), keeping the original file. Do this every build, without being asked.
- Do NOT bump the version on every build. Only edit `versionCode` / `versionName` in `AppScope/app.json5` when the user explicitly asks to build the installation package (安装包/app 包); bump `versionCode` by 1 and the patch segment of `versionName` before that build.
- After every successful build, do NOT commit, tag, or push to the repository automatically. Committing/pushing is only done when the user explicitly asks for it in the conversation.

## Screenshots / mockups (persistent user rule)

- The user's UI screenshots and design mockups (效果图) are always placed in the project folder `效果图/` (i.e. `C:\Users\LIU\Tudoupi\效果图\`). When the user mentions 截图, 效果图, mockups, or UI references, look for image files there first. The current session model cannot read images directly — use image recognition tooling to analyze them.

