# 上流 PR のバックポート

基準はエンジン `314a07ebea9fa66d2c4372803d4183c6b6919f95`（0.4.2 以降の `main`：PR #17・#20〜#23・#25、64 KiB スパース境界、GPU 上の状態ゼロ初期化、スナップショットのバックグラウンドコピーを収録済み）。ビルドでは未収録の以下のみを適用します。

| PR | コミット | 変更 |
|---|---|---|
| [#13](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/13) | `c49dc232f0261dd82afa98715f2ebbf396950162` | 64行以上の prefill でゲートを並列実行する幅条件（`CITRI_GATE_BESIDE=0` で無効化可） |

[scripts/engine-patches.sh](../../scripts/engine-patches.sh) の `upstream_prs` 順に fixed と adaptive の共通ソースへ適用します。ファイル名は PR 番号に `.patch` を付けます。IQ4 の192トークン幅などは [iq4-engine.patch](../local/iq4-engine.patch) に分離しています。

以前にバックポートしていた PR #17・#20〜#23・#25（および GPU ゼロ初期化で代替された #24）は上流へ取り込まれたため撤去しました。

## エンジン更新時

1. [更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い `./check-upstream.sh` に候補の SHA を渡します。各 PR を未変更の候補に照合した後、通常ビルドと同じ順で適用します。
2. `applicable` は順方向に適用可能、`reverse applies` は収録済みの候補、`review` は差分の確認が必要です。変更を加えてマージされた場合もあるため、判定だけで自動削除しません。適用に失敗すると検査は停止します。
3. 上流でマージされても固定版に未収録なら残します。収録を確認したら、ロック更新と同じ変更で該当番号、パッチ、表の行を削除します。一部収録なら残りの差分を作り直し、基準と変更点を記録します。
4. 検査を再実行し、ビルド後に両量子化で `TARGET_QUANT=Q4_K_XL ./test.sh --cvec` と `TARGET_QUANT=IQ4_XS ./test.sh --cvec` を実行します。実機で出力と速度も確認します。
