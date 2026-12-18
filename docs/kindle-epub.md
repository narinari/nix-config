# Kindle 購入本の EPUB 化 (khali)

自分で購入した Kindle 本を、個人利用のために EPUB へ変換する手順。

## 構成

| 役割 | 場所 | 使うもの |
|------|------|----------|
| 本の取得・鍵抽出 | libvirt VM `windows11` | Microsoft Store 版 "Amazon Kindle"、Satsuoni 版 DeDRM 同梱の `MSIXKFXArchiver` |
| 受け渡し | virtiofs | ホスト `~/kindle-work/` ⇔ ゲストのドライブ |
| DRM 解除・変換 | khali | calibre、Satsuoni 版 DeDRM プラグイン、KFX Input プラグイン |
| 保管 | NAS `/mnt/tanabe-media` | 変換済みの EPUB を `Books/`、マンガの CBZ を `Comics/` へ書き出す |

calibre ライブラリ (`metadata.db` を含む作業場所) は khali のローカルに置く。
calibre はライブラリをネットワーク共有に置くことを非推奨としており (切断や同時アクセスで DB が壊れる)、
NAS には完成品だけを書き出す。Picard と同じ「ローカルで作業 → NAS へ」の運用。

Nix で管理しているのは次の 2 点だけ。VM の中身とプラグインは手動。

- `home-manager/narinari/features/desktop/calibre.nix`: calibre 本体
- `hosts/khali/libvirt.nix`: swtpm (TPM 2.0) と virtiofsd

## なぜこの構成か (2026-12 時点)

- 旧 Kindle for PC (1.x / 2.x) は 2026-06-30 に提供終了。2025-04-22 以降の購入本は旧アプリで取得できないとされる
- wine では新しい版が `KRFDynamic.dll failed to initialize` で起動しない
- 本家 noDRM 版 DeDRM は 2023 年から更新が無く、現行の KFX DRM を扱えない
- DRM 無しで出版された本は Amazon 公式に EPUB / PDF を取得できる
  (「コンテンツと端末の管理」に項目が出る)。対象の本はそちらを使う

- Store 版 Kindle の最新版は Windows 10 にインストールできなかった (2026-12-17、VM `windows10` で確認)。
  Windows 11 のゲストが必要

## バージョンの対応 (最重要)

`MSIXKFXArchiver` は **Store 版 Kindle のビルドと 1 対 1 対応**。ファイル名の末尾がビルド番号
(例: `MSIXKFXArchiver_x64_2_4426.exe` は Kindle 1.2.4426 向け)。

- 対応表は <https://github.com/Satsuoni/DeDRM_tools/releases> のリリースノートで確認する
- Kindle が対応ビルドを超えて更新されると、新しいリリースが出るまで鍵を取れない
  → **Microsoft Store の自動更新を無効にしておく**
- DeDRM プラグインは archiver と同じリリースのものを使う

## 初回セットアップ

### ゲスト (VM `windows11`)

VM は次のコマンドで作成した (Q35 + Secure Boot 対応 OVMF + TPM 2.0、Windows 11 Pro)。
インストール時に virtio ドライバを読み込まずに済むよう、ディスクは SATA、NIC は e1000e にしている。

```sh
virt-install --connect qemu:///system --name windows11 --memory 8192 --vcpus 4 \
  --cpu host-passthrough --machine q35 --os-variant win11 \
  --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=no \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk size=80,format=qcow2,bus=sata --cdrom <Windows 11 の ISO> \
  --network network=default,model=e1000e --graphics spice --video qxl --noautoconsole
```

ライセンスは Windows 10 Pro リテール版のキーを移して使う (同時に使えるのは 1 台。`windows10` VM とは併用しない)。

1. `virsh -c qemu:///system start windows11`、virt-manager で接続
2. Windows Update を当てる
3. Microsoft Store で "Amazon Kindle" を入れ、amazon.co.jp アカウントでサインイン
4. Store の自動更新を止める。Store の画面のスイッチは管理者特権を要求されて変更できなかったので、
   「ターミナル (管理者)」でポリシーを設定する

   ```
   reg add "HKLM\SOFTWARE\Policies\Microsoft\WindowsStore" /v AutoDownload /t REG_DWORD /d 2 /f
   ```

5. Kindle のバージョンを控え、対応する archiver がリリースにあるか確認する
6. VC++ 再頒布可能パッケージ (x64) を入れる: <https://aka.ms/vs/17/release/vc_redist.x64.exe>
7. SPICE guest tools を入れる (ホストとのコピペ、解像度の自動調整):
   <https://www.spice-space.org/download/windows/spice-guest-tools/spice-guest-tools-latest.exe>

Kindle が対応ビルドの状態で、VM 停止中にスナップショットを取ってある。勝手に更新されたらここへ戻す。

```sh
virsh -c qemu:///system snapshot-list windows11
virsh -c qemu:///system snapshot-revert windows11 kindle-1.2.4426
```

### 受け渡し (virtiofs)

ホスト:

```sh
mkdir -p ~/kindle-work
virsh -c qemu:///system edit windows11
```

`<domain>` 直下に:

```xml
<memoryBacking>
  <source type='memfd'/>
  <access mode='shared'/>
</memoryBacking>
```

`<devices>` に:

```xml
<filesystem type='mount' accessmode='passthrough'>
  <driver type='virtiofs'/>
  <source dir='/home/narinari/kindle-work'/>
  <target dir='kindle-work'/>
</filesystem>
```

同じ変更は `virt-xml` でも入れられる (VM 停止中に実行)。

```sh
virt-xml -c qemu:///system windows11 --edit --memorybacking source.type=memfd,access.mode=shared
virt-xml -c qemu:///system windows11 --add-device --filesystem \
  type=mount,accessmode=passthrough,driver.type=virtiofs,source.dir=/home/narinari/kindle-work,target.dir=kindle-work
```

ゲスト: WinFsp (<https://winfsp.dev/rel/>) と virtio-win guest tools
(<https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/latest-virtio/virtio-win-guest-tools.exe>)
を入れ、サービス「VirtIO-FS Service」を「自動」にして開始する。共有がドライブ (Z: など) として見える。

virtiofs が使えない場合は、ゲストの `scp` でホスト (`192.168.122.1`) へ送る。

### ホスト (calibre プラグイン)

Satsuoni のリリースの `DeDRM_tools.zip` を展開すると、`DeDRM_plugin.zip` と `MSIXKFXArchiver_x64_*.exe` が入っている。
共有フォルダの中 (`~/kindle-work/dedrm-v<版>/extracted/`) に展開しておくと、archiver をゲストからそのまま取れる。

```sh
calibre-customize -a DeDRM_plugin.zip
curl -fsSL -o KFX_Input.zip https://plugins.calibre-ebook.com/291290.zip   # calibre のプラグイン索引
calibre-customize -a KFX_Input.zip
calibre-customize -l | grep -Ei 'dedrm|kfx'
```

プラグインの導入と鍵の登録は calibre を終了した状態で行う (起動中の画面には反映されない)。

calibre ライブラリは `~/calibre library` (ローカル)。

## 毎回の手順

1. ゲスト: Kindle で対象の本をダウンロードし、一度開いて最後のページまで進める
   (1 冊ずつ。一括だと画像が欠けることがある)
2. ゲスト: Kindle を閉じ、PowerShell で archiver を引数なしで実行する

   ```
   cd C:\KindleTools
   .\MSIXKFXArchiver_x64_2_4426.exe
   ```

   実行したフォルダに `archived_kfx\` (1 冊につき `.kfx-zip` 1 つ) と、鍵ファイル `oldbooks.k4i`・`books.keyfile` ができる。
   3 つとも共有フォルダ (`~/kindle-work/`) へコピーする。取り出し済みの本はスキップされる
3. ホスト: 鍵を DeDRM に登録する (鍵が変わったときだけ)。設定 → プラグイン → DeDRM → プラグインをカスタマイズ → Kindle for Mac/PC ebooks
   - `oldbooks.k4i`: 鍵として取り込む
   - `books.keyfile`: 「Set Keyfile」で追加の鍵ファイルとして指定する。パスで参照されるので
     `~/kindle-work/books.keyfile` を動かさない (archiver の出力で上書きすれば新しい鍵が使われる)
4. ホスト: `archived_kfx/` の `.kfx-zip` を calibre に取り込む。形式が **KFX** になれば解除成功。EPUB へ変換する
   - マンガ・固定レイアウトは、KFX Input の画像抽出 (CBZ) の方が扱いやすい場合がある
5. `ebook-viewer <file>.epub` で本文・画像・縦書き・ルビを確認する
6. NAS へ書き出す (下記)

## NAS への書き出し

まとめて書き出すときは kindle-export を使う (下の「一括書き出し」)。以下は 1 冊ずつ手動で行う手順。

GUI: 本を選んで「ディスクに保存」→「単一フォルダにディスクに保存」で `/mnt/tanabe-media/Books` (マンガは `Comics`) を選ぶ。
事前に 設定 → 本をディスクに保存 で次のようにしておく。

- 「非英語文字を英語の相当文字に変換」を **オフ** (オンだと日本語のファイル名がローマ字になる)
- 「表紙を別ファイルで保存」「メタデータを OPF ファイルで保存」をオフ (NAS に余計なファイルを置かない)
- 保存する形式: `epub` (マンガは `cbz`)
- テンプレート: `[{authors}] {title}` (NAS 既存のファイル名に合わせる)

CLI で同じことをする場合 (ID は `calibredb list` で確認):

```sh
calibredb export --to-dir /mnt/tanabe-media/Books --single-dir \
  --formats epub --template '[{authors}] {title}' \
  --dont-asciiize --dont-save-cover --dont-write-opf <ID>...
```

NAS 上のファイルは calibre の管理外になる。メタデータを直したら書き出し直す。

## 失敗時の切り分け

| 症状 | 原因と対処 |
|------|-----------|
| 取り込み後の形式が KFX-ZIP のまま | DRM 解除に失敗している。鍵が古い / 不一致。鍵を取り直して登録し、本を取り込み直す |
| 同上 (特定の本だけ) | ダウンロードが不完全。Kindle 側で本を削除し、1 冊だけ再ダウンロードする |
| archiver が `dsx120.dll MD5 not in supported map` | Kindle のビルドと archiver が一致していない。対応リリースを待つか、一致する版を使う |
| 鍵 (`ACCOUNT_SECRET`) が取れない | Kindle アプリの登録を解除し、サインインし直す |
| ゲストから共有が見えない | `VirtioFsSvc` が起動しているか、VM 定義に `memoryBacking` があるかを確認する |

## 一括書き出し (kindle-export)

calibre ライブラリの Kindle 本 (KFX) を 1 冊ずつ変換して NAS へ書き出す CLI (`pkgs/kindle-export`)。
`metadata.db` を SQLite の読み取り専用で直接読むため、calibre の GUI が起動中でも動く (`calibredb` は使わない)。
ライブラリには書き込まない。状態ファイルも持たず、NAS 上に出力ファイルがあるかどうかだけで冪等になる。

```sh
kindle-export --dry-run --limit 5   # まず試運転 (何も書かない)
kindle-export --limit 3             # 3 冊だけ実際に変換
kindle-export                       # 残りすべて
```

### オプション

| オプション | 既定値 | 説明 |
|-----------|--------|------|
| `--library DIR` | `~/calibre library` | calibre ライブラリ (`metadata.db` のある場所) |
| `--archive-dir DIR` | `~/kindle-work/archived_kfx` | `<ASIN>_EBOK.kfx-zip` の置き場。未取り込みの報告にだけ使う。無ければ報告を省く |
| `--books-dir DIR` | `/mnt/tanabe-media/Books` | EPUB の出力先。ディレクトリが無いと起動時にエラー (自動作成しない) |
| `--comics-dir DIR` | `/mnt/tanabe-media/Comics` | CBZ の出力先。同上 |
| `--limit N` | 無制限 | 新規に変換する冊数の上限 (既存でスキップした分は数えない)。試運転用 |
| `--dry-run` | オフ | 変換も書き込みもしない。各冊の「変換対象 / スキップ (既存) / DRM 解除失敗」と出力予定の語幹を表示する。Books / Comics のどちらになるかは変換するまで決まらないので表示しない |
| `-h`, `--help` | - | ヘルプを表示する |

### 振り分け規則

各冊をライブラリの形式で分類する。

- KFX がある: 変換対象
- KFX が無く KFX-ZIP だけある: DRM 解除に失敗した本。報告のみ (変換しない)
- どちらも無い: 対象外 (件数だけ報告)

変換対象は、`<comics-dir>/<語幹>.cbz` か `<books-dir>/<語幹>.epub` が既にあればスキップする。無ければ次の順で変換する。

1. `calibre-debug -r "KFX Input" -- -z` で CBZ に変換する。出力ができれば Comics へ
2. 出力が無く、ログに `does not support CBZ conversion` があれば (文字中心の本)、`-e` で EPUB に変換する。出力ができれば Books へ
3. それ以外 (CBZ が別の理由で失敗 / EPUB も失敗 / 1 冊 15 分のタイムアウト) は変換失敗として記録し、次の本へ進む

`calibre-debug` は失敗しても終了コード 0 を返すため、成否は出力ファイルが存在しサイズが 0 より大きいかで判定する。
変換はローカルの一時ディレクトリで行い、NAS へは `<最終名>.part` にコピーしてから改名する (既存ファイルは上書きしない。失敗時に `.part` は残さない)。

### ファイル名規則

語幹は `[著者] 書名`。

- 著者が複数なら ` & ` で連結、著者無しなら `[不明]`。calibre 内部の `|` は `,` に戻す
- ファイル名に使えない文字は全角に置換する: `/`→`／` `\`→`＼` `:`→`：` `*`→`＊` `?`→`？` `"`→`＂` `<`→`＜` `>`→`＞` `|`→`｜`
- 制御文字は削除、前後の空白と末尾の `.` は除去、語幹は 200 文字で切り詰める
- 同じ語幹になる本が 2 冊以上あるときは、該当する全冊の末尾に ` [<ASIN>]` を付ける (ASIN が無ければ ` [id<calibre の ID>]`)

### 出力サマリの読み方

進行中は 1 冊 1 行で `[n/total] 語幹 → Comics` / `→ Books` / `→ スキップ (既存)` / `→ 変換失敗` と表示する。終了時のサマリ:

| 項目 | 意味 |
|------|------|
| 書き出し | 今回書いた冊数 (Books / Comics 別) |
| スキップ (既存) | 出力先に既にあり変換しなかった冊数 |
| 対象外 (KFX なし) | KFX も KFX-ZIP も無い本の冊数 |
| 変換失敗 | 書名と、変換コマンド出力の末尾数行 (失敗理由) |
| DRM 解除失敗 | KFX-ZIP だけの本の書名。鍵を取り直して取り込み直す (「失敗時の切り分け」参照) |
| 未取り込み | アーカイブにあるがライブラリの `mobi-asin` に無い ASIN |

終了コード: 変換失敗か DRM 解除失敗が 1 件でもあれば 1、起動時の検証エラー (`metadata.db` が無い / 出力先ディレクトリが無い = NAS 未マウント / `calibre-debug` が PATH に無い) は 2、それ以外は 0。

## 未確認事項

動作を確認した組み合わせ (2026-12-18、日本語の文字中心の本 1 冊を EPUB 化):

| 項目 | 版 |
|------|----|
| ゲスト | Windows 11 Pro (libvirt、swtpm のエミュレーション TPM 2.0) |
| Kindle (Store 版) | 1.2.4426 |
| Satsuoni DeDRM_tools | v10.0.36 (pre-release)、`MSIXKFXArchiver_x64_2_4426.exe` |
| calibre | 9.17 |
| KFX Input | 2.35.0 |

まだ確かめていないもの。確認できたらこの節を更新する。

- マンガ・固定レイアウトの本、縦書き・ルビの本での変換結果
- Store の自動更新を止めるポリシーが実際に効き続けるか

## 参考

- <https://github.com/Satsuoni/DeDRM_tools/releases>
- <https://github.com/jokot/KindleDeDRM/blob/main/Kindle-DeDRM-Guide.md>
- <https://akitaonrails.com/en/2026/07/30/removing-drm-from-kindle-ebooks-in-2026/>
