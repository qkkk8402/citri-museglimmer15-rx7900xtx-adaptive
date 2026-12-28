# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[scripts/engine-patches.sh](../../scripts/engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 既定状態 | 有効化方法 / 備考 |
|---|---|---|---|
| 共通 | [profile-extras.patch](profile-extras.patch) | 常時適用 | GPU 計測用の追加コマンド（`CITRI_PROFILE_EXTRAS=1` で記録） |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | 常時適用 | ローカルの shaderc を使ったビルド |
| 共通（オプトイン） | [penalty-tree.patch](penalty-tree.patch) | **既定オフ** | `CITRI_PENALTY_TREE=1` で有効化。ペナルティ有効時も DFlash2 ツリー検証を使用 |
| 共通（オプトイン） | [full-attention-k64.patch](full-attention-k64.patch) | **既定オフ** | `CITRI_FULL64=1` で有効化（`capacity >= 32,768` のみ自動適用）。`KEYS=64` 動的 3 分割 Full-Attention |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch), [project.glsl](project.glsl) | 常時ビルド | 制御ベクトルの適用（`CITRI_CVEC` 指定時に使用） |

## オプトイン高速化パッチの使い方

`penalty-tree.patch` と `full-attention-k64.patch` は、出力再現性を維持するため**いずれも既定ではオフ**です。環境変数を指定せずに起動した場合は、従来どおりの上流経路で動作します。

- **Penalty-tree を有効にする場合**（`presence_penalty` / `repetition_penalty` 利用時の Decode 高速化）:
  ```sh
  CITRI_PENALTY_TREE=1 ./serve.sh --quant Q4_K_XL
  ```
- **Full-attention K64 を有効にする場合**（長文 Prefill 高速化および大容量時の VRAM 削減）:
  ```sh
  CITRI_FULL64=1 ./serve.sh --quant Q4_K_XL
  ```
  - コンテキスト容量が `32,768` 未満（例：`4,096`）の場合は、短容量での VRAM 増加を防ぐため `CITRI_FULL64=1` を指定していても自動で既存経路へフォールバックします。
- **両方を併用する場合**:
  ```sh
  CITRI_PENALTY_TREE=1 CITRI_FULL64=1 ./serve.sh --quant Q4_K_XL
  ```
- **注意点**:
  - どちらも既定経路に対して出力トークン列が変化し得ます（`penalty-tree` は幅 8/16 カーネル差・境界差および `T > 0` の直接抽選、`full-attention-k64` は 64 キー単位 softmax・動的 3 分割の丸め順序差による）。出力再現性を優先する場合は既定オフのまま利用してください。
  - 簡易比較ベンチマークは `bash bench/local_opts.sh --quick`（約 4 分）、事前確認用は `--precommit`、詳細計測は `--full` で実行できます。

## 退避・撤去済みのパッチ

- 64 KiB スパース境界（旧 `sparse-page.patch`）および旧バックポート切替（旧 `generation-options.patch`）は上流取り込みに伴い撤去しました。
- 実験的な IQ4_XS 向けパッチ（`iq4-engine.patch`, `prefill-tile.patch`）は保守負担軽減のため通常ビルドから外し、[patches/archive/iq4/](../archive/iq4/README.md) に退避しています。

[上流更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い、まず `./check-upstream.sh --latest` で適用を検査します。実験終了後のコードは Git 履歴から参照し、[測定結果](../../docs/results-history.md) と CSV を残します。
