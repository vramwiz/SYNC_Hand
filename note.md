# SYNC_Hand 作業ノート

## プロジェクトの前提

- Delphi プロジェクト名は SYNC_Hand、グループは SYNC、日本語表示名は「手の演出」。本体は SYNC_Hand.dproj と、そこから生成する SYNC_Hand.auf2。
- SYNC_WeatherFX のプロジェクト・Win64 ビルド・登録部品を継承した。ポリゴン描画には SYNC_StandFan の DrawPoly 送出、標準描画の奥行き順、カメラ判定を参考にした。
- 受領した3枚の参考資料から、掌の先端の傾き、指ごとの長さの違い、中手骨の扇状配置、親指の別系統の関節構成をモデルに反映した。

## 第2段階

- 表示項目は「ボーン表示」「手の色」「左右反転」の3つ。第1段階の「ボーンを表示」は名称と既定値が変わり、既存 AUP2 を開いたときは「ボーン表示」の既定値 OFF が適用される。
- 爪は各指の末節骨の付け根を基準に配置する。指ごとの幅、長さ、角の丸みは Hand_Model.pas の NailStyles に集約した。設定やプリセットを追加する場合は、この定義をモデル生成時に渡す形に拡張できる。
- 掌の線は手首を基準にした3本の曲線で、指の線は各関節を基準にした曲線。すべての詳細データは対応する骨の節点とローカル座標を持つ。爪とシワの色と浅い起伏は皮膚の連続面に組み込むため、別の面との深度競合が起きない。
- 両手のモデルを共有し、左右反転では頂点・法線・三角形の頂点順とボーンを反転する。色やボーン表示を変更してもモデル座標とアンカー寸法は揃う。色・視線ごとの送出頂点はエフェクトごとに再利用する。
- 検査では爪の末節骨への割り当てと各面の連結を確認し、本番 AUF2 の出力から左右反転、表示項目、着色、ボーン表示前後の形状と位置の一致を確認する。検査用の頂点は Tests/run_tests.ps1 の -SnapshotDir で取得できる。
- 追加の参考画像に合わせ、指の付け根から手首にかけての幅と指の太さを調整し、親指を指先寄りにした。前腕は手首から切断面へ向けて幅と厚みを緩やかに増やした。爪、シワ、ボーンは変更した断面と関節位置を使う。続く親指の長さ調整では、手の甲側の投影で人差し指と中指の間の水かきより親指先が約5.2モデル単位高くなるようにした。

## ビルド

Delphi 37.0 を使用する。IDE で開く場合は SYNC_Hand.dproj を選ぶ。プロジェクトルートから MSBuild で Win64 Debug、Release の順にビルドすると、最後に Release が配置される。

~~~powershell
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Hand.dproj /t:Build /p:Config=Debug /p:Platform=Win64'
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Hand.dproj /t:Build /p:Config=Release /p:Platform=Win64'
~~~

- Debug / Release の出力先は C:\ProgramData\aviutl2\Plugin\SYNC_Hand\。ビルド後イベントは DLL を AUF2 へコピーし、成功後に DLL を削除する。Release では RSM も削除する。
- DCU は Win64\Debug\DCU と Win64\Release\DCU。デバッガーホストは両構成とも D:\aviutl2_v2.1.16\aviutl2.exe。
- ユニット追加時は .dpr の in と .dproj の DCCReference を更新する。ユニット検索パスは Source\Common、Source\Lib、Source\Lib\FilterTable、Source\Plugin\Filter。
- ビルド後は警告・エラーの件数、AUF2 の更新時刻とサイズ、DLL と Release RSM の削除を確認する。AviUtl2 が対象 AUF2 を使用中なら、MSBuild の /p:DCC_ExeOutput で一時出力先を指定できる。インストール先への配置は対象ファイルを解放してから行う。

## ソースの構成

| ファイル | 担当 |
| --- | --- |
| SYNC_Hand.dpr | 初期化、終了、バージョン判定、エクスポート |
| Source/Plugin/Filter/SYNC_Hand_FilterPlugin.pas | メディアオブジェクト登録、表示チェック、インスタンスの描画資源 |
| Source/Common/Hand_Mesh.pas | スカラー場からインデックス付き三角形メッシュと法線を生成 |
| Source/Common/Hand_Model.pas | 前腕・手首・掌・親指球・5指の断面形状と、同じ基準姿勢の関節階層 |
| Source/Common/Hand_Details.pas | 骨の基準位置を使った爪とシワの配置・細分化 |
| Source/Common/Hand_Renderer.pas | 手の色・左右反転、赤いボーンと関節、AviUtl2 の DrawPoly への送出 |
| Source/Lib/AviUtl2FilterTypes.pas | 3D 用コールバックを含む自作の Delphi 用 SDK。SYNC_StandFan からコピー |
| Source/Lib/FilterTable/PluginFilterTable.pas | SYNC_WeatherFX と同じ登録処理 |
| Tests/Hand_RenderTests.dpr | メッシュ・関節と本番 AUF2 の検査 |

## モデルと描画

- X は右、Y は下、Z は奥。手の甲が手前の Z 負側を向く。前腕から指先までをスカラー場でつなぎ、閉じた1枚の表面を生成する。手首の絞りから前腕端に向かって緩やかに太くする。掌側の親指球も立体に含める。既存の配置・標準回転に使う原点は手側に置いている。
- 前腕端を根とし、手首を経由する26点の親子階層。親指は CMC・MCP・IP と指先、人差し指から小指は中手骨の基部・MCP・PIP・DIP と指先を持つ。皮膚と関節は同じモデル座標を使う。BuildHandModel の Mirror 引数で位置・法線・面の向き・関節をまとめて反転できる。
- 位置・倍率・回転とカメラ投影は AviUtl2 が適用する。通常描画時は視線に応じて手のポリゴンを奥から送出し、骨をその上に描く。カメラ制御時は骨の後に半透明の皮膚を描き、手の内側の骨を確認できるようにする。
- 共有メッシュは DLL の初期化で生成し、終了時に解放する。エフェクトごとのソート用バッファは userdata が所有する。

## 検査

~~~powershell
.\Tests\run_tests.ps1
.\Tests\run_tests.ps1 -Plugin .\Win64\Release\SYNC_Hand.auf2
~~~

- テストはメッシュの連結性、閉じた面の頂点順、骨と関節の内包、反転を検査する。本番 AUF2 を読み込み、登録・バージョン判定・ボーン表示・複数方向の描画順・カメラ描画用の頂点を検証する。
- 2026-12-02 の第2段階では、比率調整後は左右それぞれに42,590頂点、85,176三角形、26点のボーン節点を生成する。送出頂点から作った検査画像で手の甲・手のひら・斜め・側面、左手、白色とボーンを確認した。

## コメント・分割・文字コード

- ユニット先頭に目的と責務を書く。公開処理には入出力、重要な副作用、必要な場合は状態の有効範囲や所有権を書く。
- 日本語を含む .pas / .dpr / Windows PowerShell 用 .ps1 は UTF-8 BOM 付き、CRLF。1ユニットは約1,500行を目安に責務で分割する。
- SDK の型順序・サイズ・配置を変更する場合は公式定義と照合する。ホスト所有のポインターはコールバック内でのみ参照し、DLL 境界から例外を漏らさない。

## Setup

Setup は SYNC_WeatherFX の setup をフォルダーごとコピーした。内容は WeatherFX 用で、ZIP 作成処理も WeatherFX 用。SYNC_Hand の試作を確認するときは、本体をビルドして出力された AUF2 を使用する。

## AviUtl2 カタログ登録時の共通ルール

1. 概要は実際の表示で35文字以内にする。
2. 公開カタログで近い用途に使われているタグを確認し、必要なものを選ぶ。
3. ZIP は製品専用フォルダーにまとめる。配置と削除は、その製品専用フォルダー1件に限定する。
