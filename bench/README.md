# Citri 0.4.1 の計測

リポジトリのルートで `./build.sh` を実行した後、各コマンドを単独で実行します。
固定入力の計測では `cache_prompt: false` を指定します。会話中の再利用は
Terminal-Bench 側の測定に含まれます。

- `python3 bench/parity.py q4 --check` と `python3 bench/parity.py iq4 --check` は各量子化で上流の通常経路を使います。`rows16` は IQ4 の16行検証、`tree` は IQ4 の8行設定です。`--cvec` を追加すると project を有効にします。
- `python3 bench/rows16.py` は IQ4 の16行検証をオン・オフ・オフ・オンの順で比較します。検証幅の選択や応答が変わるため、本文の一致件数も表示します。
- `bash bench/check.sh` は GPU を確保せず実モデルで経路を検査します。`python3 bench/ablate.py` は通常版と IQ4 の共有メモリ配置変更版を計測し、`python3 bench/report.py` で集計します。
- `python3 bench/verify_gpu.py` は同一ビルドの通常実行と計測実行を比較します。`python3 bench/gpu_report.py` で GPU タイムスタンプを集計します。9〜15候補行を含む検証は実際の GPU スケジュールに合わせて16行として集計します。

上記のサーバー起動型ベンチは空いているポート18793を使います。起動時の環境変数による設定変更を避け、比較する量子化の GGUF を配置してください。結果は `work/ablation/` と `work/verify-gpu/` に保存されます。
`bench/prefill.py` は別途起動したポート18653のサーバーに対して実行し、出力 CSV のファイル名を引数で渡してください。

## Terminal-Bench 2.1

[最新の比較と測定条件](../RESULTS.md) から、変更ごとの結果を確認できます。

- [8件適用後の集計](data/terminal-bp25-q4-summary.csv)・[課題別](data/terminal-bp25-q4-tasks.csv) は UD-Q4 標準で CVEC 無・有を各3周測定しました。周回番号のない行が1周目、`r2` と `r3` が2・3周目です。
- [5件適用後の UD-Q4 集計](data/terminal-postpr-q4-summary.csv) と [課題別計測値](data/terminal-postpr-q4-tasks.csv) は、標準と実験版 BFS（`tree0` / `tree1`）に CVEC 無・有（`cvec0` / `cvec1`）を組み合わせた各1周の記録です。
- [0.4.1 バックポート前の集計](data/terminal-041-summary.csv) と [課題別計測値](data/terminal-041-tasks.csv)（各構成 3 周・計 24 ラン）を収録しています。計測は `fix-git`、`log-summary-date-ranges`、`regex-log`、`cancel-async-tasks`、`polyglot-c-py`、`merge-diff-arc-agi-task` の順に行いました。スコアと計測条件は [RESULTS.md](../RESULTS.md) に記載しています。

集計にはローカルの評価ハーネスが出力した `results.json` を渡します。ハーネスの実行には別途、課題データと採点用のコンテナイメージが必要です。

```sh
python3 bench/terminal-report.py --output-dir work/terminal-summary path/to/run1/results.json path/to/run2/results.json
```

## 旧版の測定値

保存済みの CSV は作成時のバージョンの結果です。旧エンジンの `rows`、`head`、`prefill` は
Q4_K の共通係数の判定を切り替えました。0.4.1 は重みの格納形式から演算経路を決めるため、
これらの判定だけを変更するテストを廃止しました。`pad16` も0.4.1では常時有効です。
旧版の `data/pad16*.csv` と `data/rows16*.csv` は `python3 bench/compare-iq4.py ファイル名` で再集計できます。
実験版 BFS の手順は [測定履歴](../docs/results-history.md) に、実装と計測スクリプトはコミット `fc4e7da` にあります。
