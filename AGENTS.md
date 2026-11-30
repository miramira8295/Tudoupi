# AGENTS.md

## Build

- Always build in app format (never plain hap-only):

  ```
  $env:Path = "D:\Program Files\Huawei\DevEco Studio\tools\node;" + $env:Path
  devecocli build --assemble-type assembleApp
  ```

- The PATH prefix is required: `node` is only available in the DevEco Studio install at `D:\Program Files\Huawei\DevEco Studio\tools\node`.
- Output: `entry/build/outputs/default/Qtube-default-signed.app` (plus hap artifacts).

## Post-build (persistent user rule)

- After every successful build, the user's unsigned app package cannot be uploaded as-is because of its `.app` extension. Copy the unsigned `.app` artifact (e.g. `entry/build/outputs/default/Qtube-default-unsigned.app`) to a `.hap`-suffixed name that includes the current `versionName` (e.g. `Tudoupi-v0.0.6-unsigned.app.hap`), keeping the original file. Do this every build, without being asked.
- On every build the user also wants the version bumped: increment `versionCode` by 1 and bump the patch segment of `versionName` in `AppScope/app.json5` before building.
- After every successful build, automatically commit and push to the `origin` remote without being asked: stage all source changes plus the new versioned artifact (`Tudoupi-v{versionName}-unsigned.app.hap`), commit with a message like `Release Tudoupi v{versionName}` (or a descriptive message when the build also ships feature work), create tag `v{versionName}`, and push both the branch and the tag.
