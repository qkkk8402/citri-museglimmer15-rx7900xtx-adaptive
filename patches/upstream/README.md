# 上流 PR のバックポート

基準は [engine.lock](../../engine.lock) の上流エンジン v0.5.1（`5436639`）です。現在ビルド時に適用する上流 PR のバックポートはありません。

[scripts/engine-patches.sh](../../scripts/engine-patches.sh) の `upstream_prs` 順に適用します。ファイル名は PR 番号に `.patch` を付けます。

以前にバックポートしていた PR #17・#20〜#23・#25（および GPU ゼロ初期化で代替された #24）は上流へ取り込まれたため撤去しました。

- v0.5.1 には #14 の動的3分割と #30〜#34 のカーネル変更が含まれています。
- [#13](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/13) は未マージでクローズされました。adaptive で適用していた64行以上のゲート並列化は通常ビルドから外し、[従来の差分](../archive/prefill-gate-beside-13.patch)を保存しました。

## バックポートの運用方針

上流更新時の撤去コストを抑えるため、今後のバックポートは次のルールを守ります。

1. **個別トグルを外部へ広げない**: バックポート PR のために `serve.sh` の環境変数バリデーション、別パッチ、旧シェーダー退避スクリプトを追加しない。
2. **1 PR = 1 パッチに完結させる**: 切り替えがどうしても必要な場合も、該当する `patches/upstream/<PR>.patch` 単体の中で `ENV[...]` を参照して完結させ、上流取り込み時は **「パッチファイル削除＋`scripts/engine-patches.sh` の `upstream_prs` から番号削除」** だけで撤去できるようにする。
3. **独自パッチをバックポートに依存させない**: `patches/local/` のパッチは上流コードのみを前提とし、バックポート PR 側の変更に依存させない。

## エンジン更新時

1. [更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い `./check-upstream.sh --latest` を実行します。現行ピンから候補までの上流コミット一覧、各 PR の適用判定、通常ビルドと同じパッチ適用を一括検査します。
2. `applicable` は順方向に適用可能、`reverse applies` は収録済みの候補、`review` は差分の確認が必要です。別実装で代替された場合（例: 旧 #24 の GPU ゼロ初期化化）もあるため、表示された上流コミット一覧と合わせて判断します。
3. 上流収録を確認した PR は、該当番号・パッチ・表の行を削除し、`./check-upstream.sh --latest --update-lock` でロックファイルを更新します。
4. `./build.sh --skip-package-download` と `./test.sh --cvec` を実行し、実機で `python3 tools/smoke.py`・`python3 tools/bench-agent.py` を確認します。
