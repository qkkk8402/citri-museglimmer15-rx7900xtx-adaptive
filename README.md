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

ビルドの並列度は `./build.sh --jobs 4` で指定できます。[ビルドとテストの詳細](docs/usage.md#ビルドとテスト) ・ [上流の更新手順](docs/usage.md#上流エンジンとコアの更新)

[engine.lock](engine.lock) は v0.5.8 に #47 をマージした `1948079`、[core.lock](core.lock) は Citri v0.2.6（`203cd5b`）です。更新後は `./build.sh` で再ビルドしてください。適用する差分は [上流PR](patches/upstream/README.md) と [独自パッチ](patches/local/README.md) に記載しています。[Terminal-Benchの測定結果](RESULTS.md) には 0.4.1（各構成 3 周・CVEC 有無）と移行前の記録を掲載しています。

## 起動

[Unsloth の配布ページ](https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF)で利用条件を確認し、次の 2 ファイルを同じディレクトリに置きます。

- `Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf`（既定）、`Muse-Glimmer-1.5-30B-UD-Q5_K_M.gguf`、または `Muse-Glimmer-1.5-30B-UD-IQ4_XS.gguf`
- `dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf`

```bash
./serve.sh --weights-dir "$HOME/models/muse-glimmer-1.5"
```

Q5_K_M 版や IQ4_XS 版を使う場合は次のように指定します。2行目は同じディレクトリにある既存の `Muse-Glimmer-1.5-30B-refusal-direction.gguf` も適用する起動例です。

```bash
./serve.sh --quant Q5_K_M
./serve.sh --quant Q5_K_M --cvec-mode project
./serve.sh --quant IQ4_XS
```

既定の adaptive は上流の best-first ツリー検証を使います。KVキャッシュの段階的な確保、出力ヘッドと作業領域の共有、待機中の画像エンコーダー解放を適用しています。[メモリ管理](docs/implementation.md#セッションとvram)。[検証方式と起動例](docs/usage.md#ツリー検証)

`--quant Q5_K_M` は外付けの [k_strips/](k_strips/) モジュール（可逆 16 行ストリップ配置＋専用 INT8 WMMA／複数行シェーダー）により、最大 16 行検証と高速な prefill／decode で動作します。`Q4_K_XL` の既定経路には影響せず、`CITRI_K_STRIPS=0` で無効化できます。

ディレクトリを省略すると、リポジトリ直下の `models/` を使います。`models/` がなければ `/usr/local/share/llm-model/muse-glimmer-1.5/` を探します。起動前に、ほかのプロセスが使っている VRAM を確認してください。

API は `http://127.0.0.1:18653/v1` で待ち受けます。認証はありません。モデル ID は `muse-glimmer-1.5-30b` です。別の端末で `python3 tools/smoke.py` を実行して確認できます。ポートを変更した場合は `python3 tools/smoke.py --port 18654` のように同じ番号を指定します。停止は Ctrl+C です。

## 設定

| オプション | 環境変数 | 既定値 | 用途 |
|---|---|---|---|
| `--weights-dir DIR` | `WEIGHTS_DIR` | 上記の探索先 | モデルディレクトリ |
| `--quant QUANT` | `TARGET_QUANT` | `Q4_K_XL` | ターゲットを `Q4_K_XL`、`Q5_K_M`、`IQ4_XS` から選択。ドラフトは共通 |
| `--mode MODE` | `MODE` | `adaptive` | `adaptive` は対応する経路で最大16行、`fixed` は上流の8行幅に制限 |
| `--opt context-ngram` | `CITRI_CONTEXT_NGRAM=1` | 無効 | 履歴からの全文転記・編集で、期待速度に応じてDFlash2を省略。反復置換では遅くなる場合があります |
| `--port PORT` | `PORT` | `18653` | ローカルの待ち受けポート（1024～65535） |
| `--cpus LIST` | `CPUS` | `2-5` | `taskset` に渡す利用可能な CPU 番号 |
| `--parallel N` | `CITRI_PARALLEL` | `1` | [GPU を交代で使うリクエスト数の上限](docs/usage.md#複数リクエストの交代実行) |
| `--context-size N` | `CONTEXT_SIZE` | `131072` | コンテキスト長。増やすと VRAM 使用量が増える場合があります |
| `--vision MODE` | `VISION` | `auto` | 画像処理モード（`auto`、`gpu`、`cpu`、`off`） |
| `--mmproj FILE` | `MMPROJ` | 自動検索 | 画像プロジェクターの GGUF |
| `--response-info MODE` | `CITRI_RESPONSE_INFO` | `standard` | [生成応答の追加情報](docs/usage.md#生成応答の情報量)を `minimal`、`standard`、`full` から選択 |
| `--stats-log FILE` | — | 無効 | [本文を含めないリクエスト統計とキャッシュ診断](docs/usage.md#リクエスト統計とキャッシュ診断) |
| `--no-models-autoload` | — | 無効 | [pi-comfy-handoff](docs/usage.md#pi-comfy-handoff-と併用する) 用にモデル未ロードで起動 |

CLI オプションは対応する環境変数より優先されます。モデルと mmproj の相対パスは起動コマンドを実行したディレクトリが基準です。`./serve.sh --help` で全オプションを確認できます。

## 関連ドキュメント

- [API の呼び出し例とビルド・テストの詳細](docs/usage.md)
- [pi-comfy-handoff との連携](docs/usage.md#pi-comfy-handoff-と併用する)
- [画像入力の設定とリクエスト](docs/usage.md#画像入力mmproj)
- [制御ベクトルの設定](docs/usage.md#muse-glimmer-15-の制御ベクトル)
- [実装、制約、ライセンス表示](docs/implementation.md)
- [UD-Q5_K_M 向け K-strips 外付けモジュール](k_strips/README.md)
- [オプトイン設定と廃止した実験機能の評価](docs/opt-in-evaluation.md)
- [ベンチマーク結果と測定条件](RESULTS.md)
- [RX 7900 XTXの最適化候補と検証状況](docs/optimization-summary.md)
