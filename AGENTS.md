# AGENTS.md

## Build

- Always build in app format (never plain hap-only):

  ```
  $env:Path = "D:\Program Files\Huawei\DevEco Studio\tools\node;" + $env:Path
  devecocli build --assemble-type assembleApp
  ```

- The PATH prefix is required: `node` is only available in the DevEco Studio install at `D:\Program Files\Huawei\DevEco Studio\tools\node`.
- Output: `entry/build/outputs/default/Qtube-default-signed.app` (plus hap artifacts).
