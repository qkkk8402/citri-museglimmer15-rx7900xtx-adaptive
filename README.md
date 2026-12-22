# Muse Glimmer 1.5 on RX 7900 XTX — Adaptive DFlash2

[Citri](https://github.com/kazuho/citri) を使い、Radeon RX 7900 XTX 1枚で Muse Glimmer 1.5 30B を動かすための非公式パッチとローカルAPIサーバーです。テキストとツール呼び出しに対応します。画像入力は無効です。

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

省略時はリポジトリ直下の `models/` を使います。サーバー起動後、別の端末から `python3 smoke.py` で確認できます。停止は Ctrl+C です。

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

## 変更点と制約

- [adaptive.patch](adaptive.patch) はドラフトの16行を1回で語彙に射影し、先頭のアンカーを除く最大15候補を扱います。greedy 時のみ8候補目以降に追加の確信度条件 0.65 を使い、8〜9候補しか残らない場合は7候補に戻します。行列演算の順序が変わるため、温度0でも回答が変わることがあります。
- [tails.patch](tails.patch) は入力末尾に128、256、384、512行の処理幅を使い分けます。[xtx.rb](xtx.rb) は入力処理用の領域をGPUに保持し、ドラフト用バッファの自己コピーを省きます。
- Q4_K の係数がブロック内で共通であることを読み込み時に検査し、検証シェーダーで重複する計算を削減します。8行版では共有メモリの配置も調整します。通常の任意の Q4_K モデルに適用できる前提ではありません。
- `MODE=fixed` でも上記の入力・メモリ・シェーダー最適化を使います。単一ユーザー向け、RAMキャッシュは4096 MiBです。サーバー自体はツールを実行しません。

## 参照元とライセンス表示

- Kazuho Oku 氏の [Citri エンジン PR #2](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/2) と [Citri コア](https://github.com/kazuho/citri/tree/1d173e9e1e47577c7782370d8f8edb7be8b0e36a) — [MIT](licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](licenses/llama.cpp.txt)
