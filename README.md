# Muse Glimmer 1.5 on RX 7900 XTX

AMD Radeon RX 7900 XTX で Muse Glimmer 1.5 30B を動かす、[Citri](https://github.com/kazuho/citri) 用の非公式パッチとローカル API サーバーです。OpenAI 互換のチャット補完、ツール呼び出し、mmproj による画像入力に対応します。

## インストール

Ubuntu 26.04 amd64、RX 7900 XTX（VRAM 24 GiB）、Mesa RADV で検証しています。Ubuntu の universe を有効にし、GPU を利用できる一般ユーザーでビルドします。

```bash
sudo apt update
sudo apt install build-essential cmake git curl ca-certificates patch python3 util-linux \
    libvulkan1 mesa-vulkan-drivers libgmp10 libffi8 zlib1g libedit2
git clone https://github.com/qkkk8402/citri-museglimmer15-rx7900xtx-adaptive.git
cd citri-museglimmer15-rx7900xtx-adaptive
./build.sh
./test.sh
```

ビルドの並列度は `./build.sh --jobs 4` で指定できます。[ビルドとテストの詳細](docs/usage.md#ビルドとテスト)

既存の環境を更新する場合も `./build.sh` で再ビルドしてください。adaptive は既定で最大8層をまとめて処理し、GPUポーリングは無効です。RX 7900 XTX の [Terminal-Bench 2.1 測定](RESULTS.md#実行スケジュールの比較) では、従来版に比べてピークVRAM使用量が約1.53 GiB減りました。

## 起動

[Unsloth の配布ページ](https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF)で利用条件を確認し、次の 2 ファイルを同じディレクトリに置きます。

- `Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf`
- `dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf`

```bash
./serve.sh --weights-dir "$HOME/models/muse-glimmer-1.5"
```

ディレクトリを省略すると、リポジトリ直下の `models/` を使います。`models/` がなければ `/usr/local/share/llm-model/muse-glimmer-1.5/` を探します。起動前に、ほかのプロセスが使っている VRAM を確認してください。

API は `http://127.0.0.1:18653/v1` で待ち受けます。認証はありません。モデル ID は `muse-glimmer-1.5-30b` です。別の端末で `python3 smoke.py` を実行して確認できます。ポートを変更した場合は `python3 smoke.py --port 18654` のように同じ番号を指定します。停止は Ctrl+C です。

## 設定

| オプション | 環境変数 | 既定値 | 用途 |
|---|---|---|---|
| `--weights-dir DIR` | `WEIGHTS_DIR` | 上記の探索先 | モデルディレクトリ |
| `--mode MODE` | `MODE` | `adaptive` | `adaptive` は最大15候補、`fixed` は最大7候補 |
| `--port PORT` | `PORT` | `18653` | ローカルの待ち受けポート（1024～65535） |
| `--cpus LIST` | `CPUS` | `2-5` | `taskset` に渡す利用可能な CPU 番号 |
| `--context-size N` | `CONTEXT_SIZE` | `131072` | コンテキスト長。増やすと VRAM 使用量が増える場合があります |
| `--vision MODE` | `VISION` | `auto` | 画像処理モード（`auto`、`gpu`、`cpu`、`off`） |
| `--mmproj FILE` | `MMPROJ` | 自動検索 | 画像プロジェクターの GGUF |
| `--no-models-autoload` | — | 無効 | [pi-comfy-handoff](docs/usage.md#pi-comfy-handoff-と併用する) 用にモデル未ロードで起動 |

CLI オプションは対応する環境変数より優先されます。モデルと mmproj の相対パスは起動コマンドを実行したディレクトリが基準です。`./serve.sh --help` で全オプションを確認できます。

## 関連ドキュメント

- [API の呼び出し例とビルド・テストの詳細](docs/usage.md)
- [pi-comfy-handoff との連携](docs/usage.md#pi-comfy-handoff-と併用する)
- [画像入力の設定とリクエスト](docs/usage.md#画像入力mmproj)
- [制御ベクトルの設定](docs/usage.md#muse-glimmer-15-の制御ベクトル)
- [実装、制約、ライセンス表示](docs/implementation.md)
- [ベンチマーク結果と測定条件](RESULTS.md)
