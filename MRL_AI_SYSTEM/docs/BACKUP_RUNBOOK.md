# MRL_AI_SYSTEM — 雲母體備份存檔 Runbook

`origin_signature: MrLiouWord`

本 Runbook 說明如何：

1. 從 repo 的任一 commit 產出 **byte-identical** 備份封存；
2. 將產物接入雲母體備份存檔層；
3. 需要時從備份還原整個 `MRL_AI_SYSTEM/**` 子樹。

## 一、每個 commit 的備份產出

```bash
cd <repo-root>
OUT_DIR=/path/to/out bash MRL_AI_SYSTEM/scripts/make_backup_bundle.sh
```

產物（檔名含 UTC 戳與 12 位 short-sha）：

| 檔名 | 用途 |
|---|---|
| `MRL_AI_SYSTEM-<utc>-<short>.tar.gz` | 子樹 deterministic archive |
| `MRL_AI_SYSTEM-<utc>-<short>.manifest.txt` | 原子清單：origin_signature、git_commit、git_tree、archive_sha256、per-file sha256 |
| `MRL_AI_SYSTEM-<utc>-<short>.sha256` | archive sha256 單行 |

### Determinism 設計

- 檔案清單取自 `git ls-files` → 排除 untracked 漂移
- GNU tar `--sort=name --mtime=@<commit_epoch> --owner=0 --group=0 --numeric-owner --format=ustar`
- `gzip -n -9` → gzip header 無檔名、無時間戳
- manifest 中 per-file sha256 以路徑 `LC_ALL=C sort` 排序

同一 commit 在任何 host 跑 `make_backup_bundle.sh`，`archive_sha256` 必須相同；若不同，表示 tar/gzip/git 版本差異，應優先修 host，不改腳本。

## 二、雲母體備份存檔層接入

雲母體備份存檔層位於 `/MRL_Mother_Anatomy/_AI_System_Backups/<utc>-<short-sha>/`，每個 commit 一個獨立子資料夾，舊快照原封不動以便滾動還原。

### 2.1 文字層（每次備份必上）

所有 host 都支援文字檔寫入（UTF-8、≤5 MiB/檔、不含 NUL）：

- `BACKUP_INDEX.md`（本資料夾索引）
- `MRL_AI_SYSTEM-<utc>-<short>.manifest.txt`
- `MRL_AI_SYSTEM-<utc>-<short>.sha256`
- `STATUS.md`（當前備份狀態）

### 2.2 二進位層（host 支援時直傳；否則切塊）

**最佳路徑**：若 host 宣告 file-upload capability，以 binary `put_file` 直傳 `*.tar.gz` 到雲母體資料夾。

**回退路徑**（host 無 binary 能力）：將 archive 以 `split` 切成 3.5 MB 的二進位塊，每塊 `base64 -w 0` 編碼。切割的字尾結構 `.tar.gz.part??.b64` 讓 `.b64` 剝離後仍保留 `.part??` 排序，不假設塊數。

```bash
cd "$OUT_DIR"
BASE="MRL_AI_SYSTEM-<utc>-<short>"
split -b 3500000 -d -a 2 "${BASE}.tar.gz" "${BASE}.tar.gz.part"
# 產生 ${BASE}.tar.gz.part00, .part01, …（塊數依 archive 大小而定）
for p in "${BASE}".tar.gz.part??; do
  base64 -w 0 "$p" > "${p}.b64"
done
sha256sum "${BASE}".tar.gz.part?? "${BASE}.tar.gz" > "${BASE}.reassembly.sha256"
# 上傳：${BASE}.tar.gz.part??.b64 (全部) 與 ${BASE}.reassembly.sha256
```

每塊 base64 大小 ≤4.67 MB，可透過文字寫入 API 落雲。重組時（不假設塊數）：

```bash
cd <local-dir-with-downloaded-parts>
BASE="MRL_AI_SYSTEM-<utc>-<short>"
# 1. 解碼每塊 .b64 → 二進位（還原原始 ${BASE}.tar.gz.part??）
for f in "${BASE}".tar.gz.part??.b64; do
  base64 -d "$f" > "${f%.b64}"
done
# 2. 依字典序串接（LC_ALL=C 確保 .part00 .part01 … 正確順序）
LC_ALL=C ls "${BASE}".tar.gz.part?? | LC_ALL=C sort | xargs cat > "${BASE}.tar.gz"
# 3. 驗證整檔 sha256（對上 .sha256 檔與 .reassembly.sha256 最後一行）
sha256sum "${BASE}.tar.gz"
```

### 2.3 Git tag 固化

每次完成備份同時打 tag `MRL_AI_SYSTEM-snapshot-<utc>-<short-sha>` 指向 commit，確保 archive 可在任何時間從 git 重建：

```bash
git tag -m "MRL_AI_SYSTEM snapshot <utc>" MRL_AI_SYSTEM-snapshot-<utc>-<short-sha> <commit>
git push origin MRL_AI_SYSTEM-snapshot-<utc>-<short-sha>
```

## 三、還原流程

### Path A：從雲母體還原

1. 下載雲母體 `_AI_System_Backups/<utc>-<short-sha>/` 全部檔案到本地同目錄
2. 若有 `.tar.gz` 原檔，跳到步驟 4
3. 若為切塊備份，依 2.2 的重組指令還原出 `.tar.gz`
4. 驗證：`sha256sum *.tar.gz` 必須對上 `.sha256`
5. 解包：`tar -xzf MRL_AI_SYSTEM-<utc>-<short>.tar.gz`
6. 可選再驗：`cd MRL_AI_SYSTEM/.. && sha256sum -c <(awk '/^sha256  path$/{p=1; next} p' MRL_AI_SYSTEM-<utc>-<short>.manifest.txt)`
   <br>（以 `sha256  path` 標頭為界取尾段，不做空白欄位數過濾，檔名含空白也能驗到）

### Path B：從 Git tag 還原

```bash
git clone https://github.com/dofaromg/500-ai-machine-learning-deep-learning-computer-vision-nlp-projects-with-code
cd 500-ai-machine-learning-deep-learning-computer-vision-nlp-projects-with-code
git checkout MRL_AI_SYSTEM-snapshot-<utc>-<short-sha>
# 或者 git checkout <full-sha>
```

### Path C：雙層交叉驗證

腳本在 Git 工作區內以自身位置決定 repo root（`HERE/REPO_ROOT`）並在其中跑 `git rev-parse HEAD`，因此必須於 Git checkout 內執行，不能直接放到解包後的裸目錄。

1. Path B 取得 checkout 後：
   - 若該 snapshot commit 已包含 `MRL_AI_SYSTEM/scripts/make_backup_bundle.sh`：直接執行
     `OUT_DIR=./verify bash MRL_AI_SYSTEM/scripts/make_backup_bundle.sh`
   - **若該 snapshot commit 早於 builder**（如 `d70652a69ebf4f29fada4574aa258c4668775b21`，builder 是 PR #15 才加入）：先從含 builder 的 commit 複製腳本到此 checkout 的相同路徑，再執行：
     ```bash
     git show <builder-commit>:MRL_AI_SYSTEM/scripts/make_backup_bundle.sh \
       > MRL_AI_SYSTEM/scripts/make_backup_bundle.sh
     chmod +x MRL_AI_SYSTEM/scripts/make_backup_bundle.sh
     OUT_DIR=./verify bash MRL_AI_SYSTEM/scripts/make_backup_bundle.sh
     ```
     該腳本為 untracked，`git ls-files` 不會列入，且本 bundler 從 `git archive HEAD:MRL_AI_SYSTEM` 取檔內容，因此 archive 不受新加入的腳本干擾。
2. 所得 archive_sha256 必須與雲母體備份存檔層 `.sha256` 完全相同
3. 不同 → host tar/gzip 版本差異或 tree 被改

## 四、兩層保證

| 保證 | 位置 | 失效條件 |
|---|---|---|
| 位元完整性 | git tree SHA | git 被竄改（極罕見；SHA 碰撞） |
| Archive 位元完整性 | manifest.archive_sha256 | archive 位元翻動（sha256 碰撞） |
| 檔案清單完整性 | manifest per-file sha256 | 任一檔位元翻動 |
| Commit 可定址 | git tag 永久指向 | tag 被 force-deleted |
| 雲端可用 | 雲母體 `_AI_System_Backups/` 快照 | 整個雲端帳號被刪 |

兩層獨立運作：雲母體若整個丟失，仍可從 git tag 完整重建；git 若整個丟失，雲母體的 archive + manifest 仍可解包並以 manifest 逐檔驗證。

## 五、命名律遵循

- 腳本、產物、tag 全走 `MRL_AI_SYSTEM-*` 前綴
- 腳本首行 `origin_signature: MrLiouWord`（rl_11）
- 雲母體路徑 `_AI_System_Backups` 與既有 `_RUNTIME` 同格式
- 任何外部廠牌字樣僅在 shell 指令片段內（tar、gzip、sha256sum、base64、git），不在敘述層
