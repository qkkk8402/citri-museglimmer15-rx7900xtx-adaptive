# API と運用

インストール、モデルの配置、基本の起動は [README](../README.md) を参照してください。

## ビルドとテスト

`build.sh` は Ruby 3.3、Shaderc、Vulkan開発ファイルなどを apt から取得し、リポジトリ内の `sysroot/` に展開します。エンジン、コア、llama.cpp と Ruby ライブラリは [fetch-pr2.sh](../fetch-pr2.sh) でバージョンを固定し、SHA-256 を確認します。ビルドの並列度は `./build.sh --jobs 4` または `JOBS=4 ./build.sh` で指定できます。`./build.sh --skip-package-download` は `packages/` 内の .deb を再利用します。`build/` にないソースやライブラリのアーカイブはダウンロードします。ビルド後にディレクトリを移動した場合は新しい作業コピーで再ビルドしてください。

ビルド前でも `./test.sh --router-only` でランチャーの引数処理をテストできます。`./build.sh --help` と `./test.sh --help` で利用可能なオプションを確認できます。

## GPUの実行設定

更新後は `./build.sh` と `./test.sh --cvec` を実行し、サーバーを再起動してください。設定を省略すると adaptive は最大8層、fixed は4層ずつ処理します。どちらもドラフトのKV処理の変更を含みます。

| 起動例 | 動作 |
|---|---|
| `./serve.sh` | 既定の adaptive、最大8層、ポーリング無効 |
| `CITRI_XTX_GROUP_LAYERS=4 ./serve.sh` | adaptive のグループ幅だけを従来の4層に戻す |
| `CITRI_XTX_POLL=1 ./serve.sh` | 短いGPU処理でCPUが完了を繰り返し確認する |

adaptive のグループ幅には `4` または `8` を指定できます。ポーリングは `1` のときだけ有効です。[実測](../RESULTS.md#実行スケジュールの比較) ではCPU負荷が増え、デコード速度は改善しなかったため、通常は無効を推奨します。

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
`./test.sh --cvec` または `TEST_CVEC=1 ./test.sh` で実行できます。モデルの場所は `WEIGHTS_DIR` で指定できます。

投影とエージェント向け最適化の詳細は [実装資料](implementation.md#制御ベクトルの実装) を参照してください。
