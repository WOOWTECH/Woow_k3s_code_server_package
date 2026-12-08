# PARITY_CONTRACT 1.4 升級準備

2026-12-02：這是未出貨的草稿。原先通知的「三代理升級」與「pi 1.x／安裝路徑升級」已由上游合併成同一組 1.4 PR；不是兩次已完成的重 build。

2026-12-07：podman #32 已合併（`86b06b6`）並發布 `4.139.1-12`，`ARG BASE` 已改成該 tag 與 OCI index digest `sha256:1984a1ad1a491d6b304180b5f2bcf46fb089c846a67042dd75f3969ddfa66333`（k3s #18 公布的值；GHCR 匿名讀回相同）。JCR 鏡像核可單為 paas-odoo-ci #952。仍未建置候選、未合併、未發布。

- [podman #32](https://github.com/WOOWTECH/Woow_podman_code_server_package/pull/32)
- [HA #35](https://github.com/WOOWTECH/Woow_ha_code_server_add_on/pull/35)
- [k3s #18](https://github.com/WOOWTECH/Woow_k3s_code_server_package/pull/18)

本版已同步 podman 的 159 個 connector 檔案及其測試，雜湊記在 `CONNECTORS_SOURCE.json`。原本同步自 PR head `336fe2b41a4c2bfbfdcef153a6c3e5e4fde92e25`；podman main 的合併提交 `86b06b6c1b63c2eedcd1263455176e290c5f3a45` 與它整棵樹逐檔相同，receipt 已改指 `86b06b6`，雜湊不變。也已更新 PaaS 的擴充版本與成品版本斷言；建置時將查核 pi／pi-acp 的 `/usr/local/bin` symlink 確實指向 `/opt/woow-pi/node_modules/`，並對 PaaS 修改後的 `/opt/SHA256SUMS` 執行完整驗證。

PaaS reminder／strict-resume 組合驗證中的兩個 pi helper 雜湊，已隨上游改為 1.7.0 的精確版本檢查一同更新，其他來源與防竄改檢查保留。已通過本機 20 項 pi MCP 測試、13 項 PaaS patch 組合測試，以及 workflow／shell lint 與 14 項 lint 陽性對照。這些是原始碼驗證，不代表候選映像或實機驗證完成。

`Dockerfile` 的 `ARG BASE` 已改成 `4.139.1-12` 的 tag 與 digest；build 前段的版本檢查（pi 1.7.0、pi-acp 0.0.35）會拒絕用舊 base 建置。**JCR 鏡像、候選 build 與 QA 租戶驗收都通過前，不得合併或發布。**

## 發布順序

1. 上游完成 HA reference-box 實機驗證（HA #35 的八項清單），解除三邊 draft。
2. 合併 podman #32、發布 `4.139.1-12`，在 k3s #18 記錄實際 index digest。
3. 用既有 `mirror-image.yml` 將該 digest 鏡像到 JCR，經既有 approval 流程完成鏡像；確認來源與目的 digest 相同。
4. 同時改本草稿 `ARG BASE` 的 tag 與 digest，移除其 DRAFT 註解及本文件的未發布狀態，重新檢查 connector receipt 是否對應最終上游 commit。pi-seed 直接繼承 base，不另維護一份 PaaS 移植版。
5. PR CI 通過後合併，dispatch `build-code-server-image.yml`，使用新的 UTC timestamp tag。建置、版本、路徑、共享檔案雜湊、登入與擴充驗證全部通過後，走 prod approval 及 promotion。
6. 使用新成品 digest 驗證一個 PaaS QA 租戶：`parity.sh`、三代理側欄對話／權限請求、Omnigent Claude strict resume 與 pi MCP refresh，以及 pi-seed 對舊設定的遷移、重啟冪等、手設 tuiMode 和其他 provider 的模型保留。
7. 按平台發布程序更新 image pin；從 Gitea 同步 chart／image 到 k3s 鏡像，記錄 PaaS prod gate 證據後，HA 才可發布到 App Store。

## 下一次 code-server 升級

第三項通知中的 code-server 4.14x 升級仍以 `hassio-addons/app-vscode` 正式 release 為前提。2026-12-02 查核 latest release 仍為 [v7.2.0](https://github.com/hassio-addons/app-vscode/releases/tag/v7.2.0)，現有合約 pin 為 4.139.1。待正式版出來，再按 §8 同一天開三邊 PR，依上述流程進行；不能用上游未發版的 main 當成已完成的正式升級。

## PaaS 路徑查核

chart 的 initContainer 與 PaaS entrypoint 都呼叫 `/usr/local/bin/pi-seed`，沒有寫死 pi 的舊全域 npm 路徑。租戶 `NPM_CONFIG_PREFIX=/home/coder/.local` 位於 chart deployment 與本 image 的 Dockerfile／驗證 workflow，用於租戶自行安裝工具；與 `/opt/woow-pi` 的映像依賴分開，租戶 bin 仍排在系統 PATH 後方。
