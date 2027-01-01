# v0.5.3 からの移行

旧差分は当時のソース用です。現行ビルドでは適用しません。旧 `--opt` 名は起動設定から削除してください。

| 旧差分または設定 | 移行先・判断 |
|---|---|
| [#37](upstream/37.patch)・[#40](upstream/40.patch) | 未マージで終了。単一トークンAttentionとK書き込みは上流の実装に戻した。新基準での個別効果は未測定 |
| [#38](upstream/38.patch) | 未マージで終了。#44 のFull Attentionと競合 |
| [matrix-2w](local/matrix-int8-2w.patch)・[slide-attn4](local/sliding-attn4.patch) | #44・#47 で同じ計算箇所が調整済み。上流の幅選択を使用 |
| [rows-swiglu-halves](local/rows-swiglu-halves.patch)・[rows-ksplit8](local/rows-ksplit8.patch)・[verify-f16-k4](local/verify-f16-k4.patch) | 旧測定で単独効果が小さく、後二者は候補のハッシュも変化。ksplit8 の FORCE_HALVES は halves の差分に依存 |
| [draft-all15](local/draft-all15.patch) | 旧11問で温度0は−3.98%、温度1は−1.20%。現行ドラフターとも衝突 |
| `context-ngram` | [#46](../../upstream/46.patch) に一本化。起動設定は継続利用可能 |

旧版の適用順は #37、#38、#40、共通パッチ、上表のローカル設定の順です。旧測定は[最適化の記録](../../../docs/optimization-summary.md)を参照してください。
