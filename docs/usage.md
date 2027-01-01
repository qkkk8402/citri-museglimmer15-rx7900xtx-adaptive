# API と運用

インストール、モデルの配置、基本の起動は [README](../README.md) を参照してください。

## ビルドとテスト

`build.sh` は Ruby 3.3、Shaderc、Vulkan の開発ファイルなどを apt から取得し、リポジトリ内の `sysroot/` に展開します。上流エンジンは [engine.lock](../engine.lock)、Citri コアは [core.lock](../core.lock) のコミットと SHA-256 で固定しています。アーカイブの取得と照合は `scripts/fetch.sh` が行い、`scripts/compile.sh` がビルドします。`./build.sh --jobs 4` または `JOBS=4 ./build.sh` で並列度を指定できます。`./build.sh --skip-package-download` は `packages/` 内の .deb を再利用します。ビルド後にディレクトリを移動した場合は新しい作業コピーで再ビルドしてください。

ビルド前でも `./test.sh --router-only` でランチャーの引数処理をテストできます。`./build.sh --help` と `./test.sh --help` で利用可能なオプションを確認できます。

## 上流エンジンとコアの更新

エンジン（`engine.lock`）には未収録の [上流 PR のバックポート](../patches/upstream/README.md) のみを適用します。更新時は各 PR の適用判定と差分を確認してください。

最初のビルド後、`./check-upstream.sh` で候補の組み合わせを検査できます。`--latest` で上流の最新 `HEAD` を自動取得し、現行ピンとの差分コミット一覧とパッチ適用結果を表示します。`--update-lock` を付けると、すべての検査を通過した場合のみ `engine.lock` と `core.lock` を更新します。

```bash
./check-upstream.sh
./check-upstream.sh --latest
./check-upstream.sh --latest --update-lock
```

検査は通常ビルドと同じパッチ処理を使い、`--update-lock` なしならロックファイルや稼働中のビルドを変更せずに実行できます。ロック更新後はサーバーを停止し、`./build.sh --skip-package-download` と `./test.sh --cvec` を実行します。再起動後に `python3 tools/smoke.py` で確認します。

## ツリー検証

adaptive の既定は上流の best-first です。候補の確率と深さ、検証コストから枝と幅を選びます。presence penalty や repetition penalty を指定した場合にも、各枝に沿った履歴でペナルティを計算してツリー検証を行います。検証幅には先頭の起点を含みます。

設定に旧 `--opt penalty-tree` や `CITRI_PENALTY_TREE` があれば削除してください。以前の直列経路と比べ、ペナルティ使用時は同じシードでも生成結果が変わる場合があります。

```bash
CITRI_TREE_LIMIT8=1 ./serve.sh --quant Q4_K_XL
```

`CITRI_TREE_LIMIT8=1` および `--mode fixed`（`MODE=fixed`）は検証幅を最大8行に制限します。

## 入力処理とGPU待機

短いGPU処理では上流のポーリングを使います。`CITRI_XTX_POLL=0 ./serve.sh` でブロッキング待機に切り替えられます。通常の起動では上流の先頭キャッシュと既知部分のトークン再利用が働きます。

### 複数リクエストの交代実行

`--parallel N`（環境変数 `CITRI_PARALLEL`）は推論を同時に進めるリクエスト数の上限です。既定の `1` は直列実行です。長い補助推論と短い通常推論が重なる場合は、まず `2` で試せます。ルーター経由でも同じ設定が有効です。

```bash
mkdir -p work
./serve.sh --parallel 2 --opt context-ngram --stats-log work/stats.jsonl
```

上流 Citri は GPU を一度に1件に割り当て、ほかに待機中の処理があれば、原則1秒以上使用した後に prefill バッチや Verify ラウンドの境界で実行権を譲ります。交代にはセッション状態を保持または退避できる空きが必要です。待ち時間に1秒の上限があるわけではありません。GPU スロット数は従来どおり VRAM の空きに応じて決まります。DFlash2 と prefill がメモリを共有する構成で `2` 以上を指定すると、上流エンジンが起動を拒否します。必要に応じて `--context-size` を小さくしてください。

`/props`、生成応答（`minimal` を除く）、統計ログの `engine_options.parallel` で設定を確認できます。効果の比較には詳細ログの `phases.admission_ms`（生成枠待ち）、`gpu_wait_ms`（最初の GPU 待ち）、`first_token_ms`、`total_ms` を使います。生成中に他のリクエストへ GPU を譲った時間は `timings.predicted_ms` から除外されます。

### ホスト側キャッシュの容量

[長文推論、保存先選択、RAM 予算の実測](session-evaluation.md)

`--cache-size MIB`（`CITRI_CACHE_SIZE`、既定値 4096）で、CPU 側の RAM に保持するチェックポイントと退避済み KV の合計予算を指定します。単位は MiB です。たとえば 8 GiB は `--cache-size 8192` です。0 にするとホスト側の退避・チェックポイントに使える容量がなくなります。GPU 上の現在の状態は引き続き利用できます。

この値は GPU 常駐枠数やコンテキスト長を変えません。プロセス全体のメモリ使用上限でもありません。セッションの保存先が tmpfs の場合、保存ファイルと復元時の一時メモリについても別に空きを確保してください。設定値は `/props` の `engine_settings.cache_size_mib`、詳細ログでは `cache.budget_bytes` と `cache.used_bytes` で予算と選択前の使用量を確認できます。

### 履歴が途中で変わる場合のチェックポイント

`--checkpoints MODE`（環境変数 `CITRI_CHECKPOINTS`）で、長いチャットの途中から計算を再開できる位置を増やせます。

| MODE | 動作 |
|---|---|
| `default` | 上流の配置を維持（既定） |
| `image` | 最初の画像の前に長いテキストがある場合、画像の少し手前のバッチ境界にも保存。履歴から画像が取り除かれる場合向け |
| `16k` | システム指示の後の長い prefill 区間を最大約16Kごとに分割。文書の途中からの書き換えや短縮向け |

追加1か所につき今回の構成ではホスト側に約138 MiBを使い、セッション退避ファイルも大きくなります。既存のキャッシュ予算は変わりません。通常の追記だけなら既定のまま使えます。入力の分割位置の変更で丸め誤差による出力差が生じる場合があります。

### 生成設定

上流の #44・#47 を含むスケジュールを使います。Q4_K_XL の再符号化経路では、49トークン以上の端数を64刻みで処理します。旧オプションの移行先は[退避一覧](../patches/archive/v0.5.3/README.md)を参照してください。

リクエストで `reasoning_effort` と `temperature` を省略すると、上流の既定値（`xhigh` と GGUF の温度）を使います。`CITRI_MUSE_VERIFY_ROWS=0` は上流にもある行単位の検証カーネルの無効化設定で、個別に指定できます。

### 履歴コピーを有効にする（`--opt context-ngram`）

入力内のファイルを一部編集して全文を返す用途に向きます。既定は無効です。各応答でまず DFlash2 を使い、直近65,536トークンに一致する続きがあれば、確定したトークンと照合します。履歴コピーで1ミリ秒あたりに進める推定トークン数が DFlash2 以上になると、コピー候補を直接メインモデルで検証します。反復置換では遅くなる場合があり、丸め誤差によって同じシードでも出力が変わることがあります。

```bash
./serve.sh --opt context-ngram
./serve.sh --opt none
```

`CITRI_CONTEXT_NGRAM=1` でも有効になります。現在は `--opt all` も履歴コピーだけを有効にします。`--no-models-autoload` と併用した場合も、指定した設定はルーターからバックエンドへ引き継がれます。パッチの詳細は [上流PR一覧](../patches/upstream/README.md) を参照してください。

### 投機デコーディングの統計

応答への追加とファイルへの追記は独立しており、どちらも既定では無効です。 `--opt all` でも有効になりません。履歴コピーを使わずに DFlash2 単独でも測れます。

```bash
mkdir -p work
./serve.sh --opt context-ngram --dflash-stats --dflash-stats-log work/dflash.jsonl
```

- `--dflash-stats`（`CITRI_DFLASH_STATS=1`）で、生成終了時の `timings.speculative` に統計を追加します。SSE では終了理由のあるチャンクに入り、`include_usage` 指定時は usage チャンクにも同じ値が入ります。集計時は応答 ID ごとに一度だけ数えてください。
- `--dflash-stats-log FILE`（`CITRI_DFLASH_STATS_LOG`）で、生成が正常終了したリクエストごとに JSONL を1行追記します。相対パスの基準は起動時の作業ディレクトリです。親ディレクトリは事前に作成してください。新規ファイルは所有者だけが読み書きできます。追記先を変更するにはサーバーを再起動します。
- ログには UTC 時刻、応答 ID、モデル、量子化形式、リビジョン、エンジン設定、終了理由と `timings` が入ります。入力・生成本文やトークン ID は保存しません。生成中の切断やエラーで中断したリクエストは対象外です。

| `timings.speculative` の項目 | 意味 |
|---|---|
| `rounds`, `verify_widths`, `anchor_only` | Verify 総回数、実行幅ごとの回数、残り容量が少なく候補を付けなかった回数 |
| `dflash2`, `context_ngram` | 方式別の `rounds`、候補数 `proposed`、採用数 `accepted`、採用数別の回数 `accepted_histogram`（添字 0〜15） |
| `context_ngram.matches`, `context_ngram.deferred` | コピー可能な候補が見つかった回数と、そのうち DFlash2 を選んだ回数。初回の比較用の見送りも含む |
| `draft_ms`, `verify_ms` | 候補作成（履歴探索や遅延処理を含む）と Verify 呼び出しに要した CPU 側の累積経過時間。GPU 専有時間や生成全体の内訳とは異なる |
| `sampling` | リクエストで指定したサンプリング設定 |

最初のトークンは prefill で決まります。Verify あたりの実生成数は `max(predicted_n - 1, 0) / rounds` で求めます。ゼロ回のときは未定義です。採用数は検証で選んだ経路の長さなので、停止条件や生成上限で出力されなかった分を含みます。速度の比較には `timings.predicted_per_second` も併用してください。

### リクエスト統計とキャッシュ診断

```bash
mkdir -p work
./serve.sh --opt context-ngram --stats-log work/stats.jsonl
# 別ターミナルで集計。末尾には prefill 時間の長い順に行番号を表示
python3 tools/summarize-stats.py work/stats.jsonl --top 10
```

`--stats-log FILE` は `--cache-stats --dflash-stats-log FILE` と同じです。環境変数は `CITRI_CACHE_STATS=1` と `CITRI_DFLASH_STATS_LOG=FILE` を併用します。既定は無効です。旧形式のログも集計できます。旧形式にない項目は不明として扱います。キャッシュ診断はサーバー側だけに記録します。投機統計は別途 `--dflash-stats` で応答に追加できます。

JSONL は既存の投機統計に次の情報を加えます（`schema: 2`）。通常は生成1件につき1行です。生成処理で検知した切断やエラーは `finish_reason` が `disconnect` または `error`、`timings` は null になります。生成開始前の入力エラー、生成完了後の配送失敗は捕捉しません。

- `instance_id` はバックエンドの初期化ごとに変わります。異なる ID の間でメモリ上のキャッシュが維持されたとはみなせません。
- `request` には入力長、出力上限、コンテキスト容量、ストリーム・キャッシュ指定、メッセージ・ツール定義・ツール結果・画像の件数、最終ロール、サンプリング設定を記録します。ツール結果の件数は入力履歴全体で数えます。
- `phases` は CPU 側の経過時間です。準備開始から初回トークンの計算までが `first_token_ms`、生成処理終了までが `total_ms` です。HTTP 転送や表示を待つ時間は含みません。`prepare_ms` は入力整形とトークン化、`admission_ms` は生成枠への入場、`gpu_wait_ms` は最初の GPU ロック待ち、`select_ms` はキャッシュ選択、`restore_ms` は状態の復元、`generation_ms` は準備後の生成処理全体です。範囲が重なるため合算はできません。
- `cache.previous_id` は同じキャッシュで直近に生成処理を終えた応答の ID、`idle_ms` はそこから今回の GPU ロック取得までの経過時間です。同じクライアントや会話とは限りません。並行動作時はファイルの行順と処理順が異なる場合があります。
- `cache` の `slots`、`sessions`、`used_bytes`、`budget_bytes` は選択前の GPU スロット数、退避セッション数、ホスト側キャッシュの使用量と予算です。`drops_total` はチェックポイントをコアの drop 処理で削除した累積回数です。すべての解放を数える値ではありません。

- `startup_ms` は同一 `instance_id` で共通です。`engine` はエンジン初期化全体、`plan` はメモリ計画、`after_plan` は計画後から初期化完了まで（重み変換や転送を含む）です。ルーターの起動や HTTP 待機時間は含みません。
- `cache.checkpoint_mode` は指定した配置、`checkpoint_positions` は選択前のアクティブなセッションの保存位置、`budget_drops` は処理中に予算確保のため drop した回数（発生時のみ）です。`gpu_session_bytes` は GPU 1枠の最大容量で、実使用量と異なります。
- ファイル復元直後の最初の生成には `cache.file_restore` が付きます。`tokens` は復元長、`reused_n` はそのリクエストで復元したスロットから再利用した長さです。`copy_from_slot` は別スロットに先頭部分をコピーするときのコピー元です。
- 保存直後にプロセスが終了する場合にも記録を残すため、詳細統計が有効な場合はセッション処理を別ファイル `FILE.slots.jsonl` に追記します。例は `work/stats.jsonl.slots.jsonl` です。保存・復元の成否、処理時間、成功時のトークン数とバイト数、スロット番号を記録します。ファイル名、トークン列、本文は含みません。入力検証で拒否した操作は含みません。

#### Hermes などで並行実行と再起動を調べる場合

`--stats-log work/stats.jsonl` を有効にしたまま、再起動後も同じ出力先を使ってください。分析時には次の2ファイルを一緒にコピーします。セッション本体のコピーは不要です。

```bash
python3 tools/summarize-stats.py work/stats.jsonl
# 保存・復元ログを別名でコピーした場合
python3 tools/summarize-stats.py work/stats.jsonl --slots work/handoff.jsonl
```

- `stats.jsonl.slots.jsonl` の `session_id` は詳細統計を有効にして保存するたびに生成するランダムな UUID です。セッションファイルにも格納され、復元と初回生成の `cache.file_restore.session_id` を結びます。以前のファイルでは省略されます。保存時に直前の生成との対応が確認できた場合は `request_id` も残ります。`prompt_end` は初回生成に使う最後の入力トークンの位置です。
- `slot_lengths` は GPU スロット番号順のトークン数です。保存・復元イベントと生成前の `cache` に記録し、選択前のスロットを `cache.active_slot` で示します。集計では保存時により長い別スロットがあった回数も表示します。長い方が本来の会話かどうかは、復元後の一致長などと合わせて判断します。
- `cache.gpu_handoffs` は GPU を譲った回数、`phases.gpu_resume_wait_ms` はその後の再取得待ちの合計です。最初の待ち時間は `gpu_wait_ms` に分けます。リクエスト間で時間が重なるため、合計は実経過時間と異なります。
- `request.message_starts` は整形後の各メッセージの [開始トークン位置, ロール] です。位置は0始まりです。先頭のシステム部分、分割された assistant の発話、最後の生成開始用ヘッダーも含みます。境界とロールの個数が揃わない場合は省略します。集計のロール別再計算量は最長一致の直後の位置で分類し、変更原因までは特定しません。
- `request.image_ranges` は画像トークンの連続区間 [開始, 終了) です。`cache.images_encoded` は重複やキャッシュ再利用を除いた実際の変換数、`phases.image_encode_ms` は変換対象の判定や必要な初期化を含む呼び出し時間です。画像付きリクエストだけに記録します。
- `cache.dropped_positions` は生成中の予算確保で削除したチェックポイントの位置です。共有ブロックは1回として数えます。

詳細統計では整形済みチャットとトークン列を走査します。再トークン化や GPU からの追加転送は行いません。

#### 全量 prefill の調べ方

1. `request.reuse` と `instance_id` を確認します。再利用を無効にした場合は `cache.decision=disabled`、比較対象が空なら `empty` です。
2. `cache.previous_prompt_common_n` と `previous_kv_common_n` は、直前の入力、生成中に KV に確定した部分を含む列との一致長です。直前の状態を識別できる場合のみ出ます。チャットの `system_changed` はテンプレート適用後の先頭システム部分の変化です。ツール定義や推論設定の変更でも変わり得ます。
3. `best_common_n` は実際に照合した全候補の最長一致、`selected_n` は選択位置、`timings.cache_n` は実際の再利用量です。最後の入力トークンは初回生成に使うため、一致長の上限は入力長から1を引いた値です。`recomputed_n` は一致したのに再計算した量で、全量を削減できるとは限りません。
4. `no_common_prefix` は一致なし、`no_reusable_position` は一致しても再開位置なし、`partial` は一致の一部だけ再利用、`matched` は最長一致まで再利用です。`source` は `cold`（再利用ゼロ）、`live`（そのまま継続）、`checkpoint`（巻き戻し）、`session`（退避状態などから復元）です。

入力や出力の本文、トークン ID、ツール名・引数、HTTP ヘッダー、エラー本文、内容のハッシュは統計に保存しません。時刻や長さ、処理の関係は分かるので、ログの共有範囲に注意してください。自動ローテーションはありません。

## テキストリクエスト

既定のポートで起動したサーバーに、OpenAI 互換のチャット補完リクエストを送信できます。

```bash
curl http://127.0.0.1:18653/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"muse-glimmer-1.5-30b","temperature":0,"reasoning_effort":"low","max_tokens":512,"messages":[{"role":"user","content":"Pythonで二分探索を実装してください。"}]}'
```

### 生成応答の情報量

`--response-info MODE`（環境変数 `CITRI_RESPONSE_INFO`）で `/v1/chat/completions` と `/v1/completions` の両方に付ける追加情報を選びます。既定は `standard` です。

| モード | 通常応答 | ストリーミング（SSE） |
|---|---|---|
| `minimal` | Citri 本来の応答。adaptive の識別情報と設定は省略 | 各チャンクから同じ情報を省略 |
| `standard` | エンジン名、バージョン、リビジョン、`engine_options` | 左記を各チャンクに追加 |
| `full` | `standard` に `engine_settings` と `generation_settings` を追加 | 詳細設定の追加は終了時のみ |

```bash
# 通信量を抑え、サーバーには詳細ログを残す
./serve.sh --parallel 2 --response-info minimal --stats-log work/stats.jsonl

# 応答から設定と投機統計の両方を確認する
./serve.sh --response-info full --dflash-stats
```

どのモードでも `model`、`usage`、`timings` の扱いは上流と同じです。`--dflash-stats` の指定は独立しており、`minimal` でも明示すれば投機統計を追加します。サーバーログと単独起動時の `/props` の情報量は変わりません。`engine_settings.response_info` で現在のモードを確認できます。

| フィールド | 内容 |
|---|---|
| `engine` | バージョン付きのエンジン名（例 `citri/0.5.8`） |
| `engine_version` | ビルド済みの上流エンジンのバージョン番号 |
| `engine_revision` | ビルド済みの上流エンジンのコミット |
| `adaptive_revision` | サーバーが参照するadaptiveのGitコミット。Gitで取得できるときのみ表示し、追跡済みファイルに変更がある場合は `-dirty` を付ける |
| `engine_options` | サーバー起動時に確定した推論オプション |
| `engine_settings` | 量子化、コンテキスト、GPU スロット、キャッシュ予算などの実行設定 |
| `generation_settings` | リクエストに適用した生成上限、シード、サンプリング設定など |

既存のモデルID `muse-glimmer-1.5-30b` は引き続き `model` に入ります。単独起動時は `GET /props` でもエンジン情報を確認できます。

`standard` と `full` で返す `engine_options` の例です。

```json
{
  "engine_options": {
    "opt_in": {"context-ngram": false},
    "cvec": false,
    "verification_mode": "adaptive",
    "verify_rows": true,
    "gpu_wait": "auto",
    "parallel": 1
  }
}
```

- `opt_in` には、`./serve.sh --help` に載る独自パッチを `--opt` と同じ名前で表示します。CLIと環境変数の優先順位を反映した値で、未指定のパッチは `false` です。
- `verification_mode` は8行に制限する設定で `fixed8`、通常は `adaptive` です。`verify_rows` は行単位の検証カーネルの設定です。
- `gpu_wait` は上流の待機方針を使う `auto` と、ブロッキング待機に切り替える `blocking` のどちらかです。
- 制御ベクトルを読み込んだときは `cvec` が `true` になります。方式、強度、適用レイヤーの一覧は `engine_settings.cvec` で確認できます。単独起動時の `GET /props` は従来の `cvec` も返します。

サーバーはツール呼び出しを返します。ツールはクライアント側で実行します。模擬ツールによる確認では、起動直後のサーバーに対して `python3 tools/bench-agent.py` を実行します。在庫照会、注文追跡、複数商品の合計について、ツール名、引数、最終回答、所要時間、再利用トークン数を確認します。模擬ツールはローカルの固定データを使います。

### 応答から実行設定を確認する

`--response-info full` で起動すると、詳細設定は通常応答の直下に入ります。SSE は `finish_reason` が設定されたチャンクと、`include_usage` 指定時の usage チャンクに入ります。単独起動時の `/props` でも `engine_settings` を取得できます。リクエスト固有の `generation_settings` は生成時だけです。

```bash
curl -s http://127.0.0.1:18653/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"こんにちは"}],"max_tokens":64}' \
  | jq '{engine_options,engine_settings,generation_settings}'
```

- `engine_settings.parallel` は同時進行枠、`gpu_sessions` は GPU 上のセッション枠、`session_bytes` は1枠を最大長まで伸ばした容量（取得できる場合）です。`cache_size_mib` はホスト側のキャッシュ予算です。`time_slice_ms` は交代判定の基準時間です。
- `quant`、`vision`、`dflash2`、`share_drafter`、`gpu_queue`、`prefill_batch`、`kv` で動作構成を確認できます。`dflash_stats` は応答への投機統計追加の有無、`stats_log` は `off`、`dflash`、`detailed` のいずれかです。保存パスや他リクエストとの一致情報は含みません。
- `generation_settings.max_tokens` は入力後の残り容量を反映した上限です。`cache_prompt` はキャッシュ再利用の指定で、実際の再利用量は `timings.cache_n` です。`seed` は未指定時にサーバーが選んだ値も含みます。`sampling` は既定値にリクエスト指定を適用した値です。チャットではテンプレートに渡す `reasoning_effort` も表示します。

## pi-comfy-handoff と併用する

Strata や llama.cpp と切り替える場合は、pi-comfy-handoff の複数モデル設定例 `examples/manager.multi.json` の `citri-adaptive` にこのリポジトリのパスを設定します。マネージャーが Citri を起動するため、同じポートで手動起動する必要はありません。

Citri を単独で外部起動する場合は、Node.js 22.19 以上で、通常の起動コマンドに次のオプションを付けます。

```bash
./serve.sh --no-models-autoload
```

別の端末で [pi-comfy-handoff](https://github.com/qkkk8402/pi-comfy-handoff) のディレクトリからビルド済みのマネージャーを起動します。

```bash
npm run manager -- --llm-backend llama.cpp --llama-url http://127.0.0.1:18653
```

Pi の OpenAI 互換 Base URL は同一ホストなら `http://127.0.0.1:8090/llama/v1`、モデル ID は `muse-glimmer-1.5-30b` です。ComfyUI の既定接続先は `http://127.0.0.1:8188` です。

起動時は単一モデル用のルーターだけが待機します。初回推論時にマネージャーが明示的にロードします。待機中に Citri へ直接推論を送ると HTTP 503 を返します。ロードと解放の受付は非同期です。`GET /models` の `data[0].status.value` で状態を確認できます。解放時には推論プロセスを終了するため、KV キャッシュも消えます。再ロード時も同じ画像入力・コンテキスト設定が適用されます。

### セッションの保存と復元

[llama-server のスロット API](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) と同じ形式で、Citri の現在のセッションを保存・復元できます。単独起動とルーター経由の両方で、既存の専用ディレクトリを `--slot-save-path DIR` または `CITRI_SLOT_SAVE_PATH` で指定します。相対パスの基準は起動時の作業ディレクトリです。未指定時は保存・復元が無効です（HTTP 501）。

```bash
install -d -m 700 "${XDG_RUNTIME_DIR:?}/citri-slots"
./serve.sh --slot-save-path "$XDG_RUNTIME_DIR/citri-slots"
```

`--slot-save-mode MODE`（`CITRI_SLOT_SAVE_MODE`）でファイルに保存するセッションとチェックポイントを選べます。更新後はコアのパッチを適用するために再ビルドしてください。pi-comfy-handoff では対象モデルの既存の `args` に `"--slot-save-mode", "adaptive"` を追加します。保存先指定と `preserveSession` も引き続き必要です。

| モード | 保存対象 | チェックポイント |
|---|---|---|
| `full`（既定） | 現在のセッション | すべて |
| `compact` | 現在のセッション | 最大4か所 |
| `adaptive`（実験用） | 並行処理時に継続中の別セッションを優先する場合あり | `compact` に中間点を最大2か所追加 |

- `compact` はシステム境界（識別できなければ最古の位置）、最初の画像の手前、直近の入力末尾、現在位置について、存在するチェックポイントだけをファイルに残します。現在の KV と状態は全量を保存します。実行中のメモリ上のチェックポイントは削除しません。復元後に古い発話を編集すると再計算が増えることがあります。
- `adaptive` は保存時に、選択済みの保存点と現在位置から最も離れた既存のチェックポイントを最大2か所追加します。各回で最寄りの位置まで16,384トークン以上ある場合に限り、同距離なら後の位置を選びます。過去のツール結果などが変わったときの再計算を減らすための処理です。追加のスナップショットは生成しません。RX 7900 XTX での今回の測定構成では、ファイル容量は `compact` と同じ会話を保存する場合に最大約290 MB増えます。
- `adaptive` の保存先の切り替えはキャッシュ再利用を許可した生成同士が GPU を交代した場合に限ります。最後に完了した生成の再利用量がゼロで、その実行中に直前に完了した別の生成がシステム部分を超えて再利用し、その状態が別の GPU スロットに残っている場合だけ、そちらを保存します。補助処理の種類は判定しません。別の会話が並行していれば、意図と違う会話を保存する可能性があります。明示的に現在の会話を保存したい場合は `full` または `compact` を使ってください。
- 詳細統計の保存イベントに `save_mode`、選択前の `active_slot`、実際の保存元 `slot`、`checkpoints_available`、`checkpoints_saved` を記録します。コアを再ビルドすると、保存成功時には保存元の全候補 `available_positions` とファイルに残した `saved_positions` もトークン位置の昇順で記録します。いずれも内部スロットの情報で、API の ID は常に 0 です。保存形式は全モード共通です。

以下は Citri に直接送る例です。ルーター経由ではモデルが `loaded` になってから操作します。

```bash
# 推論終了後、プロセス停止やアンロードの前に保存し、成功を確認する
curl -fsS --json '{"filename":"main.bin"}' 'http://127.0.0.1:18653/slots/0?action=save'

# 同じ設定・保存先で再起動して、次の推論の前に復元する
curl -fsS --json '{"filename":"main.bin"}' 'http://127.0.0.1:18653/slots/0?action=restore'
```

- 保存時は `n_saved`、`n_written`、`timings.save_ms`、復元時は `n_restored`、`n_read`、`timings.restore_ms` を返します。保存・復元は明示的な操作で、切り替え時に自動実行されません。
- `GET /slots` で確認できる保存対象は `--parallel 2` でも1セッション（ID 0）です。途中で別の推論が入ると保存対象が変わることがあります。`action=erase` は未対応です。
- ファイル形式は Citri 専用です。モデル、制御ベクトル、画像設定などが異なる構成では保存先を分けてください。トークン列を含むため、信頼できるクライアントだけにアクセスを許可し、不要なファイルは削除してください。同名で保存すると上書きされます。

## 画像入力（mmproj）

モデルと同じディレクトリに `mmproj-Muse-Glimmer-1.5-30B-Q8_0.gguf` を置いて起動します。既定のコンテキストは画像を含めて131,072トークンです。既にビルド済みなら、この画像対応のための再ビルドは不要です。

```bash
./serve.sh
# 別の端末から
python3 tools/image_request.py photo.jpg "画像に書かれている文字を読み取ってください。"
```

OpenAI 互換の `/v1/chat/completions` で、ユーザーメッセージの `content` 配列に `text` と `image_url` を指定します。`image_url.url` は PNG/JPEG の Base64 データURLです。HTTP URL やファイルパスは直接渡せません。

| 設定 | 動作 |
|---|---|
| `VISION=auto`（既定） | Q8_0、Q4_K_M、BF16 の順に探す。3 GiB を超えるファイルは CPU、それ以外は GPU。ファイルがなければテキストのみ |
| `VISION=gpu` | 初回の画像処理で GPU エンコーダーを開き、120秒間画像処理がないと解放。次の画像で再ロード |
| `VISION=cpu` | 画像エンコーダーのみ CPU を使用。テキスト生成は GPU |
| `VISION=off` | 画像入力を無効にする |
| `MMPROJ=/path/to/mmproj.gguf` | 自動検索の代わりにファイルを明示する |

`./serve.sh --vision cpu --mmproj /path/to/mmproj.gguf` のように CLI からも指定できます。サーバーのポートを変更した場合は `tools/image_request.py` の `--port` にも指定します。

自動選択でGPUを使う場合も同じ待機時間です。テキスト処理でメモリが必要な場合は早く解放されることがあります。GPU メモリが不足する場合は `./serve.sh --vision cpu` または `VISION=cpu ./serve.sh` を使用してください。[画像処理の実装と検証](implementation.md#画像処理と-vram)

## Muse Glimmer 1.5 の制御ベクトル

`Muse-Glimmer-1.5-30B-refusal-direction.gguf` をモデルと同じディレクトリに置きます。
以前のビルドから更新する場合は `./build.sh` を実行し、エンジンとシェーダーをまとめて更新してください。[制御ベクトルの配布元](https://huggingface.co/alesha-pro/Muse-Glimmer-1.5-30B-refusal-direction)

```bash
./serve.sh --cvec-mode project
```

既定の強度は 1.0、適用範囲は 1～51（両端を含む）です。任意のパスと強度も指定できます。
相対パスは `serve.sh` のあるディレクトリを基準にします。

```bash
./serve.sh --cvec-mode project \
  --control-vector-scaled /path/to/Muse-Glimmer-1.5-30B-refusal-direction.gguf:0.8 \
  --control-vector-layer-range 1 51
```

[pi-comfy-handoff と併用](#pi-comfy-handoff-と併用する)する場合は、次のようにルーターだけを起動できます。

```bash
./serve.sh --cvec-mode project --no-models-autoload
```

`--no-models-autoload` は先頭にも指定できます。モデルと制御ベクトルは `POST /models/load` で読み込み、`POST /models/unload` で解放します。再ロード時も起動時に指定したファイル、強度、層範囲が適用されます。どちらの POST も JSON 本文に `{"model":"muse-glimmer-1.5-30b"}` を指定します。

CLI 指定があるときはパスと強度の両方で CLI が優先されます。
環境変数のみで起動する場合は `CITRI_CVEC=/path/to/vector.gguf CITRI_CVEC_SCALE=0.5 ./serve.sh` のように指定します。
この場合はファイル内の `direction.0`～`direction.51` のうち、存在する層だけに適用します。強度 0 で投影を無効化できます。
CLI 指定がなく、`CITRI_CVEC` が未設定または空なら制御ベクトルは無効です。
制御ベクトルなしで比較する場合は `CITRI_CVEC='' ./serve.sh` としてください。

実モデルとベクトルを使ったグラフ構築テストは
`./test.sh --cvec` または `TEST_CVEC=1 ./test.sh` で実行できます。モデルの場所は `WEIGHTS_DIR` で指定できます。Q5_K_M 版では `TARGET_QUANT=Q5_K_M ./test.sh --cvec`、IQ4_XS 版では `TARGET_QUANT=IQ4_XS ./test.sh --cvec` を実行します。制御ベクトルの層対応とグラフのディスパッチ引数を GPU を使わずに検査します。

投影とエージェント向け最適化の詳細は [実装資料](implementation.md#制御ベクトルの実装) を参照してください。
