# API と運用

インストール、モデルの配置、基本の起動は [README](../README.md) を参照してください。

## ビルドとテスト

`build.sh` は Ruby 3.3、Shaderc、Vulkan の開発ファイルなどを apt から取得し、リポジトリ内の `sysroot/` に展開します。エンジン 0.4.1 は [engine.lock](../engine.lock)、コア 0.2.1 は [core.lock](../core.lock) のコミットと SHA-256 で固定しています。アーカイブの取得と照合は `fetch.sh` が行い、`compile.sh` がビルドします。`./build.sh --jobs 4` または `JOBS=4 ./build.sh` で並列度を指定できます。`./build.sh --skip-package-download` は `packages/` 内の .deb を再利用します。ビルド後にディレクトリを移動した場合は新しい作業コピーで再ビルドしてください。

ビルド前でも `./test.sh --router-only` でランチャーの引数処理をテストできます。`./build.sh --help` と `./test.sh --help` で利用可能なオプションを確認できます。

## 上流エンジンとコアの更新

エンジン 0.4.1 には [上流 PR のバックポート](../patches/upstream/README.md) を適用します。更新時は各 PR の適用判定と差分を確認してください。

最初のビルド後、`./check-upstream.sh [engineSHA [coreSHA]]` で候補の組み合わせを検査できます。省略したコミットはロックファイルの固定値を使います。

```bash
./check-upstream.sh
engine=$(git ls-remote https://github.com/kazuho/citri-museglimmer15-rx7900xtx HEAD | cut -f1)
core=$(git ls-remote https://github.com/kazuho/citri HEAD | cut -f1)
./check-upstream.sh "${engine:?上流エンジンの取得に失敗しました}" "${core:?上流コアの取得に失敗しました}"
```

検査は通常ビルドと同じパッチ処理を使い、ロックファイルや稼働中のビルドの変更なしに実行できます。成功したら上流の差分と取得元を確認し、出力されたコミットと SHA-256 を対応するロックファイルに反映します。サーバーを停止し、`./build.sh` と `./test.sh` を実行します。再起動後に `python3 smoke.py` で確認します。

## ツリー検証

adaptive の既定はエンジン 0.4.1 の best-first です。候補の確率と深さ、検証コストから枝と幅を選びます。サンプリングのペナルティがある場合は直列候補を使います。`--mode fixed` は上流の候補選択で検証幅を8行に制限します。検証幅には先頭の起点を含みます。

```bash
CITRI_TREE=1 ./serve.sh --quant Q4_K_XL
CITRI_TREE=1 ./serve.sh --quant IQ4_XS
CITRI_IQ4_TREE=1 ./serve.sh --quant IQ4_XS
```

`CITRI_TREE=1` は、以前の計測で BFS と呼んだ実験版の best-first です。temperature 0 かつペナルティなしで、候補スコアを温度1.5で正規化し、最有力経路を行の先頭に並べます。コンテキストの空きに応じて最大16行を使います。`CITRI_TREE_LIMIT8=1` で8行に制限できます。

IQ4_XS の `CITRI_IQ4_TREE=1` は上流の候補選択を使い、検証の既定上限を8行に設定します。両方を指定すると実験版の候補選択が優先されます。IQ4_XS では、どちらの指定でもローカルの16行シェーダーと入力処理を有効にします。cvec も併用できます。演算順や候補選択の違いで、同じ入力でも生成文が変わることがあります。

## 入力処理とGPU待機

`CITRI_IQ4_PREFILL=1 ./serve.sh --quant IQ4_XS` でIQ4_XS向けの入力シェーダーを試せます。ツリーのオプションと併用して入力シェーダーを従来の経路に戻すには `CITRI_IQ4_PREFILL=0` を指定します。

短いGPU処理では上流のポーリングを使います。`CITRI_XTX_POLL=0 ./serve.sh` でブロッキング待機に切り替えられます。通常の起動では上流の先頭キャッシュと既知部分のトークン再利用が働きます。テキスト断片のローカルLRUも使う場合は `CITRI_PIECE_CACHE=1` を指定します。

### UD-Q4 のバックポートと生成設定

切り替えを初めて使う前に `./build.sh` で再ビルドします。`./serve.sh` の `CITRI_BACKPORTS` は既定で `1` です。`0` を指定すると、表の8項目の既定値を一括で無効にします。個別に `0` または `1` を指定すると、一括設定より優先されます。この設定で切り替えるのは表の処理です。ビルドにはローカルの互換パッチも適用されます。

| PR | 環境変数 | `1` の動作 |
|---|---|---|
| #13 | `CITRI_GATE_BESIDE` | 64行以上の prefill で attention とゲート射影を並列実行 |
| #17 | `CITRI_TOOL_NAMESPACE` | ツール呼び出しの名前空間のずれを補正 |
| #20 | `CITRI_CU_TILE64` | CU モードの INT8 prefill で64トークン幅のタイルを使用 |
| #21 | `CITRI_XTX_TAILS` | 128・256・384トークンの末尾バッチを選択。対応する IQ4 入力処理では192トークンも候補 |
| #22 | `CITRI_VERIFY_OPT` | 同期を減らした検証シェーダーと、16行のスライディングウィンドウ付き attention のゲート並列化を使用 |
| #23 | `CITRI_AGENT_TAIL16` | 16行対応時に64トークン未満の末尾を最大16行で処理。fixed や8行制限時は最大8行 |
| #24 | `CITRI_REUSE_ZEROES` | 新しい会話で状態を初期化するとき、同じ長さのゼロ文字列を再利用 |
| #25 | `CITRI_RETUNE_VERIFY` | DFlash2 の8行・16行検証の基準時間を19.77・19.97 msに設定。`0` では19.23・20.77 ms |

`CITRI_LOCAL_SAMPLING=0` を指定すると、リクエストで省略した推論強度と温度に、上流の既定値（`xhigh` と GGUF の温度）を使います。通常は `CITRI_LOCAL_SAMPLING=1` で `low` と `0` を使います。どちらの場合もリクエストの `reasoning_effort` と `temperature` が優先されます。`CITRI_MUSE_VERIFY_ROWS=0` は上流にもある行単位の検証カーネルの無効化設定で、個別に指定できます。

```bash
CITRI_BACKPORTS=0 CITRI_LOCAL_SAMPLING=0 ./serve.sh --quant Q4_K_XL
```

## テキストリクエスト

既定のポートで起動したサーバーに、OpenAI 互換のチャット補完リクエストを送信できます。

```bash
curl http://127.0.0.1:18653/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"muse-glimmer-1.5-30b","temperature":0,"reasoning_effort":"low","max_tokens":512,"messages":[{"role":"user","content":"Pythonで二分探索を実装してください。"}]}'
```

サーバーはツール呼び出しを返します。ツールはクライアント側で実行します。模擬ツールによる確認では、起動直後のサーバーに対して `python3 bench-agent.py` を実行します。在庫照会、注文追跡、複数商品の合計について、ツール名、引数、最終回答、所要時間、再利用トークン数を確認します。模擬ツールはローカルの固定データを使います。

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

## 画像入力（mmproj）

モデルと同じディレクトリに `mmproj-Muse-Glimmer-1.5-30B-Q8_0.gguf` を置いて起動します。既定のコンテキストは画像を含めて131,072トークンです。既にビルド済みなら、この画像対応のための再ビルドは不要です。

```bash
./serve.sh
# 別の端末から
python3 image_request.py photo.jpg "画像に書かれている文字を読み取ってください。"
```

OpenAI 互換の `/v1/chat/completions` で、ユーザーメッセージの `content` 配列に `text` と `image_url` を指定します。`image_url.url` は PNG/JPEG の Base64 データURLです。HTTP URL やファイルパスは直接渡せません。

| 設定 | 動作 |
|---|---|
| `VISION=auto`（既定） | Q8_0、Q4_K_M、BF16 の順に探す。3 GiB を超えるファイルは CPU、それ以外は GPU。ファイルがなければテキストのみ |
| `VISION=gpu` | 画像の初回処理時に GPU エンコーダーを開き、処理後に閉じる |
| `VISION=cpu` | 画像エンコーダーのみ CPU を使用。テキスト生成は GPU |
| `VISION=off` | 画像入力を無効にする |
| `MMPROJ=/path/to/mmproj.gguf` | 自動検索の代わりにファイルを明示する |

`./serve.sh --vision cpu --mmproj /path/to/mmproj.gguf` のように CLI からも指定できます。サーバーのポートを変更した場合は `image_request.py` の `--port` にも指定します。

GPU メモリが不足する場合は `./serve.sh --vision cpu` または `VISION=cpu ./serve.sh` を使用してください。[画像処理の実装と検証](implementation.md#画像処理と-vram)

## 実験用の最適化

以下の設定は制御ベクトルの有無にかかわらず指定できます。

| 環境変数 | 動作 |
|---|---|
| `CITRI_PIECE_CACHE=1` | 通常テキスト断片のトークン化結果を再利用 |
| `CITRI_FAST_GREEDY=1` | 貪欲サンプリング時の直列候補選択を簡略化 |
| `CITRI_XTX_GROUP_LAYERS=4` | adaptive のグループあたりの層数を既定の 8 から 4 へ変更 |

各オプトイン設定の実測評価と今後の整理方針は [オプトイン独自機能の評価と整理方針](opt-in-evaluation.md) を参照してください。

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
`./test.sh --cvec` または `TEST_CVEC=1 ./test.sh` で実行できます。モデルの場所は `WEIGHTS_DIR` で指定できます。IQ4_XS 版では `TARGET_QUANT=IQ4_XS ./test.sh --cvec` を実行します。制御ベクトルの層対応とグラフのディスパッチ引数を GPU を使わずに検査します。

投影とエージェント向け最適化の詳細は [実装資料](implementation.md#制御ベクトルの実装) を参照してください。
