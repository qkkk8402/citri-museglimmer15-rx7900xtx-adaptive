# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[scripts/engine-patches.sh](../../scripts/engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 更新時の確認点 |
|---|---|---|
| 共通 | [profile-extras.patch](profile-extras.patch) | GPU 計測用の追加コマンド |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | ローカルの shaderc を使ったビルド |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch), [project.glsl](project.glsl) | 制御ベクトルの適用 |

- 64 KiB スパース境界（旧 `sparse-page.patch`）および旧バックポート切替（旧 `generation-options.patch`）は上流取り込みに伴い撤去しました。
- 実験的な IQ4_XS 向けパッチ（`iq4-engine.patch`, `prefill-tile.patch`）は保守負担軽減のため通常ビルドから外し、[patches/archive/iq4/](../archive/iq4/README.md) に退避しています。

[上流更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い、まず `./check-upstream.sh --latest` で適用を検査します。実験終了後のコードは Git 履歴から参照し、[測定結果](../../docs/results-history.md) と CSV を残します。
