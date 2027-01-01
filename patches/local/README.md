# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[scripts/engine-patches.sh](../../scripts/engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 既定状態 | 備考 |
|---|---|---|---|
| 共通 | [profile-extras.patch](profile-extras.patch) | 常時適用 | GPU 計測用の追加コマンド（`CITRI_PROFILE_EXTRAS=1` で記録） |
| 共通 | [dflash-stats.patch](dflash-stats.patch) | 既定無効 | [投機デコーディングの統計](../../docs/usage.md#投機デコーディングの統計)を応答と JSONL に個別出力。上流 #46 の後に適用 |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | 常時適用 | ローカルの shaderc を使ったビルド |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch), [project.glsl](project.glsl) | 常時ビルド | 制御ベクトルの適用（`CITRI_CVEC` 指定時に使用） |

なお、非 recode K-quant（`UD-Q5_K_M` 等）向けの 16 行ストリップ配置・専用シェーダーおよび Ruby 拡張は、上流エンジンへのパッチ衝突を避けるため独立ディレクトリ [k_strips/](../../k_strips/) にまとめて外出ししています（`CITRI_K_STRIPS=0` で無効化可）。

## オプトインと過去の実験

履歴コピーは[上流PR #46](../upstream/README.md)として適用します。[利用方法](../../docs/usage.md#生成設定)。旧実験パッチは[移行一覧](../archive/v0.5.3/README.md)、IQ4_XS の旧専用経路は[実験記録](../archive/iq4/README.md)を参照してください。
