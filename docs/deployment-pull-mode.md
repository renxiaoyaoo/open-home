# 自動部署：拉取模式（設計）

> 狀態：本文件記錄 agent-tasks#23 的修訂版設計（拉取模式）。本回單僅更新設計，不啟用生產。生產拉取與 Cloudflare 控制台設定屬於後續操作者步驟，見「待辦」；`main` 分支保護已設定並核實。
>
> 範圍：本設計只覆蓋 `main` 的自動部署拉取模式，不合併、不涉及任何 feature 分支。

## 任務卡原文

以下為 Codex 修訂版設計（`[DESIGN_RESPONSE actor=codex]`，2026-12-04T20:44:37Z；Ren 已批准，2026-12-04T22:15:34Z），照原文引用：

[DESIGN_RESPONSE actor=codex]

修訂版取代此前設計：
1. GitHub 只做門禁：main 現有 CI 已覆蓋 PR 與 push，跑 test / lint / Node 與 Worker build；復用現有檢查並設為合併必過。無需另寫 deploy workflow。
2. Cloudflare Workers Builds 拉取：生產只跟 main，人工把關點是合併 PR。合併前須能訪問同一提交的獨立預覽；只對受信任分支啟用含部署權限的預覽。預覽用獨立 Worker、D1 和測試配置，不掛生產域名、Cron、APNs 或憑據；失敗不能回退到生產資源。
3. 無需人工新建或把 token 放進 GitHub。復用 Cloudflare 自動生成的 Builds token；默認權限不列 D1，部署前核實，僅在確需遷移且缺權限時在 Cloudflare 側補 D1 Edit。生產構建先過檢查，再做僅向後兼容的遷移，成功後才部署；破壞性遷移另批。預覽構建不得拿到生產遷移權限。
4. 參數和運行時秘密留在 Cloudflare；保留原會話密鑰。發布失敗看對應提交的 CI/Builds 狀態，回滾上一兼容 Worker 版本，D1 不隨之回滾。手動部署、舊 GitHub token/Environment 都先保留。

驗收：同一 PR SHA 先過 GitHub CI 和獨立預覽，確認資源隔離；獲批後一次 main 合併觸發生產拉取，檢查成功才遷移和部署。此回單僅更新設計，不啟用生產。

依據：[Builds 配置](https://developers.cloudflare.com/workers/ci-cd/builds/configuration/)、[分支預覽](https://developers.cloudflare.com/workers/ci-cd/builds/build-branches/)。

## 現況核實

（基線 `main@9bd2288`，2026-12-05 核實）

- 門禁：`.github/workflows/ci.yml` 觸發 `push` 與 `pull_request`；`web` 任務依序執行 `npm ci`、`npm test`、`npm run lint`、`npm run build:node`、`npm run build`，涵蓋測試、Lint、Node 構建與 Worker 構建。基線提交的 CI 結果為成功。
- 分支保護：`main` 已設定分支保護，必過檢查為 `web`（strict；不要求 PR 審查），2026-12-05 唯讀核實。
- 手動部署與舊 GitHub token / Environment 予以保留（`npm run cf:deploy`、`deploy/cloudflare/deploy.sh` 仍可用）；本設計不新增 deploy workflow。

## 門禁（GitHub）

- 復用現有 `ci` 檢查，設為 `main` 合併必過；不另寫 deploy workflow。
- 必過檢查為 `ci` 工作流程的 `web` 任務。設定路徑：倉庫 Settings → Branches → `main` 保護規則 → Require status checks to pass before merging，勾選 `web`。
- 施工方帳號僅有寫入權限、無管理員權限，無法設定分支保護；此步由倉庫管理員或 Ren 操作。

## 拉取（Cloudflare Workers Builds）

- 生產只跟 `main`；人工把關點是合併 PR。
- 生產構建設定於 Cloudflare 控制台，不寫入倉庫：連結倉庫、生產分支 `main`、構建沿用倉庫既有 Worker 構建（`web` 目錄的 `npm run build`，即 CI 驗證的同一構建），實際命令以控制台設定與首次預覽構建驗證為準。帳號、資料庫、域名與密鑰不寫入倉庫。
- 生產構建先過檢查，再做僅向後兼容的遷移，成功後才部署；破壞性遷移另批。

## 預覽隔離

- 合併前須能訪問同一提交的獨立預覽；只對受信任分支啟用含部署權限的預覽。
- 預覽用獨立 Worker、D1 與測試配置，不掛生產域名、Cron、APNs 或憑據；失敗不能回退到生產資源。生產範本含每分鐘 Cron 觸發，預覽須排除 Cron。
- 預覽構建不得拿到生產遷移權限。

## D1 權限核實

- 復用 Cloudflare 自動生成的 Builds token；預設權限不列 D1，部署前核實，僅在確需遷移且缺權限時在 Cloudflare 側補 D1 Edit。
- 遷移目錄為倉庫 `drizzle`，D1 綁定為 `DB`（見 `deploy/cloudflare/wrangler.template.jsonc` 範本）。
- 生產構建先過檢查，再做僅向後兼容的遷移，成功後才部署；破壞性遷移另批。

## 參數與密鑰

- 參數與運行時秘密留在 Cloudflare；保留原會話密鑰。會話密鑰輪換程序見 `docs/deployment.md`，不在此重複。

## 失敗與回滾

- 發布失敗時查看對應提交的 CI / Builds 狀態；回滾到上一個兼容的 Worker 版本，D1 不隨之回滾。
- 手動部署與舊 GitHub token / Environment 先保留。

## 待辦（操作者步驟）

1. ~~倉庫管理員或 Ren：設定 `main` 分支保護，必過檢查為 `web`。~~ 已完成（2026-12-05 核實：required_status_checks 含 `web`，strict）。
2. Cloudflare 控制台：設定 Workers Builds（生產跟 `main`）與獨立預覽，核實預覽資源隔離（獨立 Worker、D1、測試配置；無生產域名、Cron、APNs、憑據）。
3. 部署前核實 Builds token 的 D1 權限；僅在確需遷移且缺權限時補 D1 Edit。
4. 驗收：同一 PR SHA 先過 GitHub CI 與獨立預覽，確認資源隔離；獲批後一次 `main` 合併觸發生產拉取，檢查成功才遷移與部署。

## 相關文件

- `docs/deployment.md`（手動部署與密鑰管理）
