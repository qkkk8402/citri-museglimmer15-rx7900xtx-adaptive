# 実装と検証

## 動作検証環境

検証環境は Ubuntu 26.04 amd64、Ryzen 7 5700X、RAM 64 GiB、RX 7900 XTX 24 GiB、Mesa RADV です。ほかの GPU、OS、量子化形式は未検証です。

この環境の Vulkan ドライバーはスパースメモリの割り当てに64 KiB境界を要求します。[sparse-page.patch](../sparse-page.patch) でセッション領域と共有領域の見積もりを64 KiBに揃えています。上流更新時には両方の境界を確認してください。

## DFlash2 と入力処理

エンジン 0.4.1 と Citri コア 0.2.1 を使用します。層を最大8層ずつまとめる処理、ドラフトのKV書き込みとRoPEの並行処理、短いGPU処理のポーリングは上流に含まれています。`CITRI_XTX_POLL=0` は短い処理もブロッキング待機に切り替えます。

- 上流の best-first は深さに応じて候補確率を補正し、推定検証コストから幅を選びます。枝ごとのRoPE位置と祖先マスクを設定し、採択経路のKVと特徴量を詰めます。`MODE=fixed` はこの検証の幅を8行に制限します。[上流の候補選択](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/blob/b8746f59b03a056dcdf295fac7c27717a25e3888/lib/citri/engine/museglimmer15/rx7900xtx/dflash2.rb)
- `CITRI_TREE=1` は候補スコアを温度1.5で正規化し、起点からの確率の積が最大の枝を順に伸ばします。最有力経路を先頭に並べて親番号を振り直すことで、この経路を採択したときに行の移動を省けます。検証と採択後の処理は上流と共用します。[iq4-tree.rb](../iq4-tree.rb)
- IQ4_XSにはブロックごとに係数が異なるQ4_Kも含まれます。ローカルの16行シェーダーは全係数を読み、SwiGLUと量子化用最大値計算にも対応します。`CITRI_IQ4_TREE=1` 単独では上流の候補探索を既定で8行幅に制限します。
- IQ4_XSの入力処理オプションでは、FP16行列積のタイルを64行×128トークンにし、共有メモリの行間隔を136バイトにします。入力末尾の129〜192トークンには192トークン用スケジュールを使います。[prefill-tile.patch](../prefill-tile.patch)

Terminal-Bench の合計時間にはモデルが選んだ解法の生成時間とツールの実行時間が含まれます。0.4.1（各構成 3 周）と旧版の測定値を掲載しています。[測定結果](../RESULTS.md)

## 画像処理と VRAM

GPU で未キャッシュの画像を処理する際は、入力用の一時領域をいったん VRAM から解放し、次の入力処理で再確保します。RX 7900 XTX 24 GiB、adaptive、Q8_0 の GPU エンコードで、反復テキストと PNG（800×520）・JPEG（900×540）の2枚を含む入力130,306トークンを処理し、画像の英数字と図形を正しく読み取れました。約25 ms 間隔で観測したカード全体の VRAM 使用量の最大値は約21.3 GiB でした。解像度や他のプロセスによって変わります。[画像入力の設定](usage.md#画像入力mmproj)

## 制御ベクトルの実装

Citri は有効化の際に指定した層に次の投影を適用します。[制御ベクトルの設定](usage.md#muse-glimmer-15-の制御ベクトル)

`h -= scale * dot(h, v) * v`

投影は `muse_norm_scalar` の融合カーネル内で branch 加算と次の attention norm の量子化の間に実行します。この経路では層ごとの追加ディスパッチが不要です。CLI と環境変数は同じ融合カーネルを使います。適用対象は推論中のターゲットモデルの層出力に限ります。

- [cvec-norm.patch](../cvec-norm.patch) は `muse_norm_scalar` に control vector 用パラメータと
  workgroup 内の dot product・残差更新を追加します。[build-cvec.sh](../build-cvec.sh) が
  `build/optimized/muse_norm_scalar_project.spv` と、融合が無効な場合のフォールバック用
  `project.spv` / `project_prompt.spv` を生成します。`optimize.sh` からも実行されます。
- [cvec.rb](../cvec.rb) は stock の FFN branch 繰り越しと 4 演算融合を維持したまま、層 `L` の
  ベクトルを次の層 `L+1` の attn norm 融合 unit に渡します。group 末尾の層
  （通常の8層構成では 7, 15, …, 47, 51）は `add_normalized` の融合 unit 内で投影します。
- 制御ベクトルの arena 予約は 4 words（16 バイト）単位に切り上げ、後続の weight・
  活性化バッファのアラインメントを崩しません。融合投影があるグループだけで専用の正規化シェーダーを読み込みます。
- グループ末尾の加算に投影を融合できない場合は独立命令 `op43` を記録し、そのグループだけで
  `project.spv` と `project_prompt.spv` を読み込みます。`CITRI_NORM_ADD=0` はこの経路を
  グループ末尾で強制する検証用設定です。途中の層は融合したままで、計算順の違いにより出力が変わる場合があります。
- 3 回反復した性能・合格率の比較は [RESULTS.md](../RESULTS.md) を参照してください。

## キャッシュと入力末尾

旧版では CVEC 有効時に、候補選択の簡略化、テキスト断片のキャッシュ、特殊トークン索引、システムメッセージ末尾のチェックポイント、短い入力末尾の 16 行処理も有効にしていました。0.4.1 への移行後は CVEC と独立して設定します。

先頭のシステムメッセージの再利用、既知の会話先頭のトークン再利用、特殊トークン索引は上流の実装を使用します。追加の `CITRI_PIECE_CACHE=1` は、特殊トークンの分割後に通常テキストの断片が完全一致した場合にトークン列を再利用します。語彙ごとのRAM上のLRUで、KVキャッシュとは独立しています。[token-cache.rb](../token-cache.rb)

16行対応時は短い入力末尾を既定で最大16行処理し、`CITRI_AGENT_TAIL16=0` で最大8行に戻せます。`CITRI_FAST_GREEDY=1` は、貪欲サンプリングで直列候補を選ぶ経路に適用します。ツリー検証ではツリー用の候補選択を使います。

## 参照元とライセンス表示

- Kazuho Oku 氏の [Citri エンジン 0.4.1](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/tree/b8746f59b03a056dcdf295fac7c27717a25e3888) と [Citri コア 0.2.1](https://github.com/kazuho/citri/tree/2cb10c3bf696401aa9316d701968da5e6e4c68b5) — [MIT](../licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](../licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](../licenses/llama.cpp.txt)
