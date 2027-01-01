# 上流PRのバックポート

[engine.lock](../../engine.lock) の基準は v0.5.8＋#47（`1948079`）。#44・#47 は上流版を使用します。

| 差分 | 取り込み元 | 有効化 |
|---|---|---|
| [46.patch](46.patch) | [#46](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/46) の `9684b2a` を基準上に統合した差分。期待速度で履歴コピーを選択 | `./serve.sh --opt context-ngram`（既定無効） |
| [51.patch](51.patch) | [#51](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/51) `0d70058`。会話長に応じたKVメモリ確保 | 常時適用 |
| [52.patch](52.patch) | [#52](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/52) `689326c`。出力ヘッドと一時領域の共有 | 常時適用 |
| [53.patch](53.patch) | [#53](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/53) `bb724f7`。GPU画像エンコーダーを120秒の待機後に解放 | GPU画像入力時 |

閉じられた #37・#38・#40 の差分と撤去理由は[移行一覧](../archive/v0.5.3/README.md)に記載しています。[他PRの評価](../../docs/optimization-summary.md)。

[scripts/engine-patches.sh](../../scripts/engine-patches.sh) の `upstream_prs` で適用順を管理し、起動時のスイッチは `local_opt_patches` に登録します。上流採用時は環境変数の扱いを確認してから差分と番号を外します。スイッチの提供を終了する場合だけ登録も削除します。

## エンジン更新時

1. [更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い `./check-upstream.sh --latest` を実行します。現行ピンから候補までの上流コミット一覧、各 PR の適用判定、通常ビルドと同じパッチ適用を一括検査します。
2. `applicable` は順方向に適用可能、`reverse applies` は収録済みの候補、`review` は差分の確認が必要です。別実装で代替された場合（例: 旧 #24 の GPU ゼロ初期化化）もあるため、表示された上流コミット一覧と合わせて判断します。
3. 上流収録を確認した PR は、該当番号・パッチ・表の行を削除し、`./check-upstream.sh --latest --update-lock` でロックファイルを更新します。
4. `./build.sh --skip-package-download` と `./test.sh --cvec` を実行し、実機で `python3 tools/smoke.py`・`python3 tools/bench-agent.py` を確認します。
