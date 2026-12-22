# Muse Glimmer 1.5 on RX 7900 XTX — Adaptive DFlash2

[Citri](https://github.com/kazuho/citri) を使い、Radeon RX 7900 XTX 1枚で Muse Glimmer 1.5 30B を動かすための非公式パッチとローカルAPIサーバーです。テキスト、ツール呼び出し、mmproj による画像入力に対応します。

既定の `adaptive` はドラフトの確信度に応じて最大15候補を検証します。手元のTerminal-Bench 2.1の6課題では、可変候補版と7候補版はどちらも全問に合格し、合計時間はそれぞれ178.9秒と201.0秒でした。各1回の測定で、解法やコマンドの待ち時間の違いを含みます。[課題別の結果と測定条件](RESULTS.md)

## 動作環境

検証環境は Ubuntu 26.04 amd64、Ryzen 7 5700X、RAM 64 GiB、RX 7900 XTX 24 GiB、Mesa RADV です。Vulkan が動作し、GPU にアクセスできるユーザーで実行します。ほかのGPU・OS・量子化形式は未検証です。起動前に他の推論サーバーなどのVRAM使用量を確認してください。

## ビルド

Ubuntu の universe を有効にし、以下を実行します。ビルド本体は一般ユーザーで実行してください。

```bash
sudo apt update
sudo apt install build-essential cmake git curl ca-certificates patch python3 util-linux \
    libvulkan1 mesa-vulkan-drivers libgmp10 libffi8 zlib1g libedit2
git clone https://github.com/qkkk8402/citri-museglimmer15-rx7900xtx-adaptive.git
cd citri-museglimmer15-rx7900xtx-adaptive
./build.sh
./test.sh
```

`build.sh` は Ruby 3.3、Shaderc、Vulkan開発ファイルなどを apt から取得し、リポジトリ内の `sysroot/` に展開します。エンジン、コア、llama.cpp と Ruby ライブラリは [fetch-pr2.sh](fetch-pr2.sh) でバージョンを固定し、SHA-256 を確認します。ビルドの並列度は `JOBS=4 ./build.sh` のように指定できます。ビルド後にディレクトリを移動した場合は新しい作業コピーで再ビルドしてください。

## モデルと起動

[Unsloth の GGUF](https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF) から、次の2ファイルを同じディレクトリに用意します。モデルは同梱していません。配布元の利用条件を確認してください。

- `Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf`
- `dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf`

```bash
WEIGHTS_DIR="$HOME/models/muse-glimmer-1.5" ./serve.sh
```

省略時はリポジトリ直下の `models/` を使い、このディレクトリがなければ `/usr/local/share/llm-model/muse-glimmer-1.5/` を探します。サーバー起動後、別の端末から `python3 smoke.py` で確認できます。停止は Ctrl+C です。

```bash
curl http://127.0.0.1:18653/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"muse-glimmer-1.5-30b","temperature":0,"reasoning_effort":"low","max_tokens":512,"messages":[{"role":"user","content":"Pythonで二分探索を実装してください。"}]}'
```

| 環境変数 | 既定値 | 用途 |
|---|---|---|
| MODE | adaptive | `fixed` で従来の最大7候補 |
| PORT | 18653 | localhost 専用、認証なし |
| CPUS | 2-5 | taskset に渡す利用可能なCPU番号 |
| CONTEXT_SIZE | 131072 | 最大コンテキスト。大きくするとVRAM不足の可能性あり |

## pi-comfy-handoff と併用する

Node.js 22.19 以上で、通常の起動コマンドに次のオプションを付けます。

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

GPU で未キャッシュの画像を処理する際は、入力用の一時領域をいったん VRAM から解放し、次の入力処理で再確保します。RX 7900 XTX 24 GiB、adaptive、Q8_0 の GPU エンコードで、反復テキストと PNG（800×520）・JPEG（900×540）の2枚を含む入力130,306トークンを処理し、画像の英数字と図形を正しく読み取れました。VRAM 使用量は約25 ms間隔で観測したカード全体の最大値が約21.3 GiB でした。解像度や他のプロセスによって変わります。メモリ不足の場合は `VISION=cpu ./serve.sh` を使用してください。掲載ベンチマークはすべてテキストのみです。

## 変更点と制約

- [adaptive.patch](adaptive.patch) はドラフトの16行を1回で語彙に射影し、先頭のアンカーを除く最大15候補を扱います。greedy 時のみ8候補目以降に追加の確信度条件 0.65 を使い、8〜9候補しか残らない場合は7候補に戻します。行列演算の順序が変わるため、温度0でも回答が変わることがあります。
- [tails.patch](tails.patch) は入力末尾に128、256、384、512行の処理幅を使い分けます。[xtx.rb](xtx.rb) は入力処理用の領域をGPUに保持し、ドラフト用バッファの自己コピーを省きます。
- Q4_K の係数がブロック内で共通であることを読み込み時に検査し、検証シェーダーで重複する計算を削減します。8行版では共有メモリの配置も調整します。通常の任意の Q4_K モデルに適用できる前提ではありません。
- `MODE=fixed` でも上記の入力・メモリ・シェーダー最適化を使います。単一ユーザー向け、RAMキャッシュは4096 MiBです。サーバー自体はツールを実行しません。

## 参照元とライセンス表示

- Kazuho Oku 氏の [Citri エンジン PR #2](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/2) と [Citri コア](https://github.com/kazuho/citri/tree/1d173e9e1e47577c7782370d8f8edb7be8b0e36a) — [MIT](licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](licenses/llama.cpp.txt)

## Muse Glimmer 1.5 の制御ベクトル

[配布元](https://huggingface.co/alesha-pro/Muse-Glimmer-1.5-30B-refusal-direction) の
`Muse-Glimmer-1.5-30B-refusal-direction.gguf` をモデルと同じディレクトリに置きます。
以前のビルドから更新する場合は `./build.sh` を実行し、エンジンとシェーダーをまとめて更新してください。

```bash
./serve.sh --cvec-mode project
```

既定の強度は 1.0、適用範囲は 1～51（両端を含む）です。任意のパスと強度も指定できます。
相対パスは serve.sh のあるディレクトリを基準にします。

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

Citri の Vulkan 推論でターゲットの各指定層の出力に
`h -= scale * dot(h, v) * v` を適用します。投影は `muse_norm_scalar` の融合カーネル内で
branch 加算と次の attention norm の量子化作業の間に実行されるため、層ごとの追加ディスパッチは
発生しません。DFlash のドラフトとモデルファイルは変更しません。
CLI と環境変数は同じ融合カーネルを使います。CLI 指定があるときはパスと強度の両方で CLI が優先されます。
環境変数のみで起動する場合は `CITRI_CVEC=/path/to/vector.gguf CITRI_CVEC_SCALE=0.5 ./serve.sh` のように指定します。
この場合はファイル内の `direction.0`～`direction.51` のうち、存在する層だけに適用します。強度 0 で投影を無効化できます。
旧パッチを適用したビルドから移行するときは、必ず `./build.sh` でエンジンも再構築してください。
CLI 指定がなく、`CITRI_CVEC` が未設定または空なら制御ベクトルは無効です。ファイルの自動読み込みは行いません。
制御ベクトルなしで比較する場合は `CITRI_CVEC='' ./serve.sh` としてください。

実モデルとベクトルを使ったグラフ構築テストは
`TEST_CVEC=1 ./test.sh` で実行できます。モデルの場所は `WEIGHTS_DIR` で指定できます。

最適化の実装:

- [cvec-norm.patch](cvec-norm.patch) は `muse_norm_scalar` に control vector 用パラメータと
  workgroup 内の dot product・残差更新を追加します。[build-cvec.sh](build-cvec.sh) が
  `build/optimized/muse_norm_scalar_project.spv` と、融合が無効な場合のフォールバック用
  `project.spv` / `project_prompt.spv` を生成します。`optimize.sh` からも実行されます。
- [cvec.rb](cvec.rb) は stock の FFN branch 繰り越しと 4 演算融合を維持したまま、層 `L` の
  ベクトルを次の層 `L+1` の attn norm 融合 unit に渡します。group 末尾の層
  （3, 7, …, 51）は `add_normalized` の融合 unit 内で投影します。
- 制御ベクトルの arena 予約は 4 words（16 バイト）単位に切り上げ、後続の weight・
  活性化バッファのアラインメントを崩しません。投影を融合できない場合
  （`CITRI_NORM_ADD=0` など）は従来の standalone `op43` 経路にフォールバックします。
- 3 回反復した性能・合格率の比較は [RESULTS.md](RESULTS.md) を参照してください。

### エージェント利用時の最適化

更新後にサーバーを再起動してください。
`./serve.sh --cvec-mode project` で以下が有効になります。投影強度、対象層、DFlash の信頼度しきい値は従来どおりです。

- ツール定義を含む先頭のシステムメッセージが 512 トークン以上で最初の保存対象区間内に収まるとき、最初の `<|eot|>` 直後にも状態を保存します。同じセッションキーで先頭トークン列が完全一致した場合に再利用します。RAM の既存予算内で 1 件約 139 MiB を使い、初回は保存コストがかかります。`CITRI_AGENT_PREFIX=0` で無効化できます。
- adaptive の短い入力末尾（63 トークン以下）を一度に最大 16 行処理します。`CITRI_AGENT_TAIL16=0` で 8 行に戻せます。保存位置や処理幅により浮動小数点の丸めが変わり、温度 0 でも生成文が変わる場合があります。
- 履歴に現れる特殊トークン候補を一度の走査で絞り、本文中の記号の扱いは既存のトークナイザーに任せます。`CITRI_INDEX_SPECIALS=0` で無効化できます。
- 融合シェーダーは投影方向の読み取り値を内積と残差更新で共有し、Q8 出力のないグループ末尾では統計計算前に残差を書き出します。
- 全フェーズが温度 0 のとき、DFlash の候補ごとに 16 個の ID と確率表を構築する処理を省きます。`CITRI_FAST_GREEDY=0` で従来の候補選択に戻せます。
- 特殊トークン分割後の通常テキストが完全一致する場合にトークン列を再利用します。ツール定義や履歴の文字列と ID を語彙ごとに RAM に保持します。概算 4 MiB の LRU で、語彙を閉じると破棄します。リクエスト間での保持を避けたい場合は `CITRI_PIECE_CACHE=0` を指定してください。KV キャッシュとは独立しています。

`TEST_CVEC=1 BENCH_GREEDY=1 bash test.sh` で各層の GGUF データ、部分適用とフォールバック、候補列と乱数状態、履歴のトークン列を確認し、CPU 処理を計測できます。

起動直後のサーバーに対し `python3 bench-agent.py` を実行すると、模擬ツールで在庫照会、注文追跡、複数商品の合計を検証できます。ツール名、引数、最終回答、所要時間、再利用トークン数を確認します。外部サービスへの問い合わせはありません。
