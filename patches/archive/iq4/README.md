# 実験用 IQ4_XS パッチの退避先

通常ビルドおよびテストからは切り離した、実験的な IQ4_XS 向け独自パッチ・ビルド手順・テストの保存場所です（`./check-upstream.sh`・`./build.sh`・`./test.sh` では適用されません）。

- `iq4-engine.patch`: IQ4_XS 向けの 192 トークン prefill・16 行検証カーネル経路（エンジン `314a07e` 基準）
- `prefill-tile.patch`: `muse_matrix_f16.comp` を 64 行 × 128/192 トークンへ変更するシェーダーパッチ
- `optimize.sh`: 当時の `muse_verify_rows16` / `iq4_prefill_{128,192}` ビルド手順
- `test-rows16.rb`: IQ4_XS 16 行検証スケジュールの検査スクリプト

なお、`./serve.sh --quant IQ4_XS` 自体は上流 Citri 標準の非 recode 経路（`--disable-recode` 相当）で引き続き利用できます。
