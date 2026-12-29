# SDR-Master

RTL-SDR を使用した macOS 向けネイティブ統合 SDR アプリケーションです。  
日本の **ワンセグ TV**、**FM / ワイドFM / AM / 短波ラジオ**、さらに **16種類のデジタル／データ・アマチュア無線モード** と **エアバンド／特小／マリン／LCR／DCR／警察・消防・鉄道／広帯域スキャナ** をひとつのアプリ（SwiftUI + C++ DSP）で受信・復調・録画できます。

> **ライセンス**: [GNU General Public License v3.0 (GPL-3.0-or-later)](LICENSE)

---

## 主な機能

### 1. ワンセグ TV（ISDB-T）
- **ライブ視聴 & 録画**: MP4（QuickTime 互換）または無劣化 MPEG-TS（`.ts`）保存
- **ARIB STD-B24 字幕表示 & `.srt` 同時出力**: ライブオーバーレイ表示と UTF-8 SubRip（`.srt`）別ファイル保存に対応
- **滑らか表示（フレーム補間）**: FFmpeg `libavfilter` の動き補償 `minterpolate` により `15 fps (原画)` / `30 fps (滑らか)` をリアルタイム切替
- **番組表（EPG）**: ワンセグ L-EIT（PID `0x0027`）からスケジュール・拡張記述子を取得、一括更新・ワンクリック選局
- **予約録画 & 省電力裏録画（ヘッドレス）**: タイマー予約・アイドルスリープ抑止・映像／音声デコードを行わないバックグラウンド録画
- **UHF 13–52ch チャンネルスキャン** & リアルタイム受信テレメトリ（SNR / MER / CFO / SCO / RS訂正）

### 2. SDR ラジオ
- **WFM ステレオ**（19 kHz パイロット PLL・38 kHz 復調・日本標準 50 µs ディエンファシス）
- **AM / USB / LSB / NFM** 復調 & 1024-bin リアルタイム RF スペクトラム表示
- **チャンネル自動スキャン**（FM / AM / 短波、SNR しきい値調整・ピーク集約・プリセット一括登録）
- 関西・関東 FM / ワイドFM / AM / ラジオNIKKEI プリセット & お気に入り登録
- **M4A (AAC 128k) / WAV (48 kHz 無圧縮)** 録音（TV・ラジオ・データ受信で画面上部の共通コントロールバーに統一）
- **予約録音 & 省電力裏録音（ヘッドレス）**: 録音設定シート（`⌘T`）から手動タイマー予約・形式/保存先/自動停止設定・一覧管理に対応（`聴取せず録音` 切替可）。radiko XML 番組表の「録音予約」ボタンからのワンクリック予約や、プリセット右クリックからの即時「聴取せず録音（ヘッドレス）」、アイドルスリープ抑止にも対応（2台接続時は視聴しながら並行裏録音可能）
- **周波数スケール目盛り**: ラジオおよびアマチュア無線のチューニングバー下にバンド別の周波数目安（目盛り・ラベルクリックでジャンプ）を表示
- **任意の番組情報取得（radiko 公開 XML）**: デフォルト **OFF** のチェックボックス式（ON時のみ現在放送中の番組名・出演者・番組表を取得）

### 3. デジタル／データ受信・アマチュア無線（16モード）
| モード | 主な周波数 | 概要 |
|---|---|---|
| **航空機 ADS-B** | 1090 MHz | Mode-S プリアンブル検出・CRC-24（1bit訂正）・便名/高度/速度/CPR座標・国籍/航空会社アイコン・蛍光グリーンレーダー（`HIDE` 時は国旗＋高度のみ表示） |
| **航空機 ACARS** | 131.25–131.95 MHz | 地域別4波同時 2400 bps AM-MSK（日本 `131.25/131.45/131.55/131.95` 等）・機体/便スタック表示 & 本文新着順グループ化・チャンネル別受信数 & CRC ERR・TXT保存 |
| **航空機 VDL2** | 136.65–136.975 MHz | 次世代航空データリンク（D8PSK 31.5 kbps・RRC整合・`(25,20)`ヘッダFEC・`RS(255,249)`・AVLC/ACARS-over-AVLC/XID・4波同時・TXT保存） |
| **船舶 AIS** | 161.975 / 162.025 MHz | Ch A/B 2波同時 GMSK 9600 bps・HDLC/CRC-16・船舶レーダー＆一覧（`HIDE` 時はマークのみ表示） |
| **アマチュア無線 APRS** | 144.660 / 144.640 MHz | 1200 bps AFSK + 9600 bps G3RUH FSK 2波同時・AX.25/Mic-E/サードパーティ(`}`)/直接受信（蛍光グリーン）・IGate経由（紫ひし形）表示・レーダー＆TXT保存 |
| **D-STAR D-PRS** | 438.01 MHz / 任意 | 4800 bps GMSK・Radio Header FEC・Slow Data・GPS-A (CRC-16)・NMEA・20文字テキスト・直接（蛍光グリーン）/ IGate経由（紫ひし形）レーダー表示 |
| **気象バルーン（ゾンデ）** | 403–405 MHz | Vaisala RS41（4800 bps GFSK）/ Meisei iMS-100（2400 bps マンチェスター） |
| **気象衛星 METEOR-M** | 137.9 / 137.1 MHz | LRPT 72 kbps QPSK・軟判定 Viterbi (K=7)・CCSDS ASM/PRBS・コンステレーション＆PNG保存 |
| **気象庁 気象FAX (JMH)** | 3622.5 / 7795.0 / 13988.5 kHz | USB・APT 300/450 Hz 自動検出・自動位相ロック・位相/傾き補正・IOC 576 画像描画＆PNG保存 |
| **海上保安庁 NAVTEX** | 424 kHz（和文）/ 518 kHz（英文） | 100 baud FSK・CCIR-476・SITOR-B DX/RX FEC修復・通報自動抽出＆TXT保存 |
| **ISM 帯センサー** | 315 / 429 / 433.92 / 920 MHz | 適応型 OOK 復調・Nexus-TH / Prologue / Oregon v2.1 / EV1527/PT2262 解析・OOK-RAW 表示 |
| **デジタル通信 FT8** | 430.51 / 144 / HF MHz | UTC 15秒スロット同期・8-GFSK / Costas 7×7・LDPC(174,91) / CRC-14・リニア USB AGC・4096点矩形窓 FFT・2パス波形減算・インライン微調整 (`±100Hz`/`±1kHz`) & RF ゲイン調整・オートコントラスト WF・オフライン全世界マップ（`HIDE` 対応）・TXT保存 |
| **モールス符号 (CW) / アマチュア帯** | 433 / 145 / HF MHz | CW(USB)/USB/LSB/AM/NFM/WFM/C4FM/DV 受信・アナログ/デジタル AUTO 識別（デフォルト OFF）・スケルチ・クリック選局 RF ウォーターフォール・外部設定 `cw_bands.json`・欧文/和文復号＆録音/TXT保存 |
| **画像通信 SSTV** | 145.8 / 430.8 / HF MHz | VIS 自動検出・Martin M1/M2 / Scottie S1/S2 / Robot 36 / PD120 (ISS) RGB 画像復調＆PNG保存 |
| **伝搬ビーコン WSPR** | 144.49 / 432.3 / HF MHz | UTC 2分スロット同期・WSPR-2 K=32 Fano 逐次復号・144.489 MHz 初期選択・オフライン全世界伝搬マップ（`HIDE` 対応）・サブバンド WF・距離計算＆TXT保存 |
| **文字通信 RTTY / PSK31** | 430.5 / 144 / HF MHz | RTTY (ITA2 Baudot, 45.45/50/75 baud, 170/425/850 Hz) / BPSK31 (Varicode + AFC)・430.500 MHz 初期選択・音声スコープクリック選局 |

> **レーダーマップ共通機能**: ADS-B / AIS / APRS / D-PRS / FT8 / WSPR では、Natural Earth による**完全オフライン全世界正距方位図法マップ**（距離リング・動的スケールバー・QTH 現在地/グリッド設定・ズーム自動/手動切替）を搭載し、スクリーンショット撮影時にコールサインや自局グリッドを一括非表示にできる **`[HIDE]`** ボタンを備えています（ADS-B は国旗＋高度のみ残し、その他はマークのみ表示）。

### 4. その他（アナログ受信・デジタル RF モニタ・広帯域掃引）
- **エアバンド / ミリタリー**: 民間航空（VHF `118–136 MHz` AM）および自衛隊・米軍（UHF `225–400 MHz` AM）の地域・空港/基地プルダウン、編集可能な外部設定 `airband_presets.json`、メモリー追加・削除、スケルチ連動スキャン
- **特定小電力（特小）**: ARIB STD-T67（12.5 kHz NFM）レジャー単信 9ch / ビジネス単信 11ch / レピータ上下各 27ch の選択・グループスキャン
- **マリン VHF（国際VHF）**: Ch 16（`156.800 MHz`）ワンクリック選局・主要 25ch 一覧・全chスキャン
- **LCR（デジタル小電力コミュニティ無線）**: ARIB STD-T99（142 / 146 MHz 帯 18ch、6.25 kHz 間隔）※スペクトラム＆ウォーターフォール監視のみ（音声復調なし）
- **DCR（デジタル簡易無線 登録局）**: ARIB STD-T98 令和5年増波対応（351 MHz 帯 地上 82ch・上空 15ch、6.25 kHz 間隔）。4FSK 同期・LICH/SACCH（UC・秘話有無・通話種別・ID）・イベントログ保存に対応。外部 `libmbe.dylib` をユーザーが自己責任で導入している場合は **秘話なし（平文）** 通話のみ音声再生に対応（秘話 ON の通信はミュート維持）
- **警察デジタル / 消防デジタル / 鉄道デジタル**: 各割り当て周波数帯（警察 `150 / 350 / 360–390 MHz`、消防 `260–266 MHz`、鉄道 `373 / 365 / 400–420 MHz` 等）の帯域スライダー＋周波数スケール付き RF 監視 ※暗号化・デジタル方式の復調／音声出力なし
- **鉄道アナログ**: 防護無線（`373.2750 MHz`）・JR 入換・作業連絡・乗務員 VHF・私鉄防護等の NFM 受信＆代表 12ch スキャン
- **広帯域パノラマスキャナ**: 指定周波数帯（`24–1760 MHz`）を自動ホップ掃引し、広帯域スペクトラム＋ピークホールド＋ウォーターフォールと検出ピーク一覧を表示。クリックまたは「受信」ボタンで即座にその周波数を受信できます。

### 5. ハードウェア対応
- **RTL-SDR 複数挿し対応**: 「ワンセグ用」「ラジオ用（Blog V4 優先）」「裏録画・裏録音／予約用（空きドングル優先）」を個別に割り当て可能。2台以上接続時は視聴しながら裏録画・裏録音・データ受信を並行実行できます。
- **RTL-SDR Blog V4 対応**: Homebrew 版 `librtlsdr 2.0.3` により内蔵 HF アップコンバータ・`Bias-T 4.5V` 給電・自動検出（`[Blog V4]`）に対応。

---

## 動作要件

- macOS 14 (Sonoma) 以降（Apple Silicon / Intel 両対応）
- Xcode Command Line Tools（`xcode-select --install`）
- Homebrew パッケージ:
  - `librtlsdr`（Blog V4 対応の 2.0 系推奨）
  - `ffmpeg`（`libavformat`, `libavcodec`, `libavfilter`, `libavutil`, `libswscale`, `libswresample`）
- RTL-SDR USB ドングル（RTL2832U ベース）

---

## ビルド・起動方法

```bash
# 1. 依存ライブラリをインストール
brew install librtlsdr ffmpeg

# 2. リリースビルド（GUI + CLI）
swift build -c release

# 3. macOS アプリバンドルを生成
./scripts/build_app.sh

# 4. 起動
open build/SDR-Master.app
```

### CLI ツール (`sdrmaster-cli`)

```bash
# 接続デバイスの確認
.build/release/sdrmaster-cli --list-devices

# チャンネルスキャン
.build/release/sdrmaster-cli --scan --start 13 --end 52

# 指定チャンネルを15秒間録画（同名 .srt 字幕ファイルも自動出力）
.build/release/sdrmaster-cli --device 0 --channel 15 --duration 15 --record-mp4 out.mp4
```

---

## ハードウェアに関する補足

- **Fitipower FC0013 チューナ**（通常帯域 22〜1100 MHz）のドングルでは、22 MHz 未満（AM中波・短波・気象FAX・NAVTEX・HF帯 FT8/CW/WSPR/RTTY）はダイレクトサンプリングでの受信となります（ダイレクトサンプリング時は RTL2832U デジタル AGC を自動有効化し、`14.4–28.8 MHz` 第2ナイキスト帯の USB/LSB 反転も自動補正）。ローカル AM 局は **ワイドFM（90〜95 MHz）** のプリセットを推奨します。なお、VHF/UHF 対応モードは通常の RTL-SDR でそのまま受信を体感できるよう **430 / 144–145 MHz 帯を初期選択** にしています（FT8 `430.510`・WSPR `144.489`・RTTY `430.500`・SSTV `145.800`・アマチュア帯 `433.000`・APRS `144.660/144.640`・D-PRS `438.010`・ACARS/VDL2・ISM `433.920` MHz）。
- AM中波・短波・気象FAX・NAVTEX・HF帯 FT8/CW を良好に受信するには、**RTL-SDR Blog V4**（500 kHz〜1.766 GHz）や外付けアップコンバータ、および小型アクティブ・ループアンテナ（MLA-30+ 等）の組み合わせがおすすめです。
- **FT8 の時刻同期と周波数安定度**: FT8 は UTC 15秒スロット同期のため、macOS の「日付と時刻を自動的に設定」(NTP) を有効にし、時刻誤差 ±1秒以内での利用を推奨します。狭帯域モードのため、TCXO 搭載機（Blog V4 等）だとさらに安定して復調できます。
- **D-PRS（D-STAR）について**: 公開仕様である JARL D-STAR の Radio Header と Slow Data（GPS-A / NMEA / 20文字メッセージ）のみを復調し、特許保護された AMBE 音声コーデックは含んでいません。
- `Bias-T 4.5V` 給電は対応アクティブアンテナ使用時のみ有効にしてください。非対応アンテナでは故障・短絡の恐れがあります。

---

## 法令・規約に関する注意と免責事項

1. **受信専用・電波法第59条（秘密の保護）**  
   本アプリは**受信専用**であり、日本国内で放送やアマチュア無線（APRS / D-PRS / FT8 / CW）を含む無線を**受信すること自体は免許不要で合法**です。ただし、特定の相手方に対して行われる無線通信（航空機 ACARS / VDL2・エアバンド・特小・マリン VHF 等）の内容または存在を第三者へ漏洩・公開（SNS 投稿等）・窃用することは電波法第59条で禁止されています。受信データの取り扱いは必ず各自の責任で法令を遵守してください。
2. **著作権法**  
   ワンセグ放送の録画やラジオの録音は、著作権法で認められた私的利用の範囲内に留めてください。
3. **radiko 公開 XML 機能について**  
   ラジオモードの「番組情報取得 (radiko XML)」はデフォルト **OFF** のオプトイン実験機能です。公式公開 API ではなく非公式エンドポイント（`https://radiko.jp/area` および `https://radiko.jp/v3/program/today/{AREA}.xml`）を参照するため、仕様変更等により予告なく利用できなくなる場合があります。自己責任でご利用ください。
4. **無保証**  
   本ソフトウェアは現状のまま無保証で提供されます。開発者は本ソフトウェアの利用により生じたいかなる損害についても責任を負いません。

---

## ライセンスとサードパーティ依存関係

本プロジェクトは **[GNU General Public License v3.0 (GPL-3.0-or-later)](LICENSE)** の下で公開されています。

### 同梱サードパーティソースコード（Vendored）
- [kgoba/ft8_lib](https://github.com/kgoba/ft8_lib) — **MIT License**（`Copyright (c) 2018 Kārlis Goba`、全文: [Sources/CIsdbtDemod/ft8_lib/LICENSE](Sources/CIsdbtDemod/ft8_lib/LICENSE)）  
  FT8 / FT4 のコア LDPC(174, 91)・CRC-14・Costas/Gray テーブル・77bit メッセージ符号化／復号ファイルのみを `Sources/CIsdbtDemod/ft8_lib/` に同梱しています（`kiss_fft` や CLI ツールは含みません）。  
  ※ FT8 の LDPC(174, 91) パリティ検査行列は [WSJT-X](https://wsjt.sourceforge.io/)（GPL-3.0-or-later）の公開仕様に由来しており、本プロジェクトの GPL-3.0-or-later ライセンスと完全互換です。

### 同梱地図データ・謝辞（Acknowledgments）
- [Natural Earth](https://www.naturalearthdata.com/)（`1:50m Physical Vectors — Land`, **Public Domain**）  
  *Made with Natural Earth. Free vector and raster map data @ [naturalearthdata.com](https://www.naturalearthdata.com/).*  
  全世界の正距方位図法レーダーマップ（ADS-B / AIS / APRS / D-PRS / FT8 / WSPR）を完全オフラインで描画するため、`ne_50m_land` の海岸線データを軽量バイナリ（`Sources/SDRMasterApp/Resources/ne_50m_land.bin`、詳細／広域 2 LOD）に変換して同梱しています。

### 動的リンク外部ライブラリ（Homebrew から導入）
リポジトリにはバイナリを同梱せず、ユーザー環境で Homebrew から導入・ビルドする構成です：

- [librtlsdr](https://osmocom.org/projects/rtl-sdr/wiki) — GPL-2.0-or-later
- [FFmpeg](https://ffmpeg.org/) — GPL-3.0-or-later / LGPL-2.1-or-later（Homebrew ビルド構成に準拠）

### Apple macOS システムフレームワーク
- `SwiftUI`, `Accelerate`, `AVFoundation`, `CoreAudio`, `AudioToolbox`, `CoreVideo`, `CoreGraphics`, `CoreLocation`, `ImageIO`, `QuartzCore`, `AppKit`

### 特許・プロプライエタリコーデック非同梱 & オプションの外部 `libmbe` 連携
- 本アプリおよびリポジトリには、DVSI AMBE / AMBE+2 などのプロプライエタリ／特許対象音声コーデックや `mbelib` のソースコード／バイナリを**同梱していません**。
- 標準状態（`libmbe` 未導入）でも、以下は本体のみで動作します：
  - アナログ NFM / C4FM (YSF) / D-STAR DV の自動識別（AUTO）
  - D-STAR DV の Radio Header / Slow Data / GPS-A / NMEA / 20文字メッセージ復号
  - C4FM (YSF) の FICH（種別 / DG-ID）/ コールサイン（SRC / DEST / DL / UL）/ GPS 復号
  - DCR（ARIB STD-T98 4FSK）のフレーム同期・LICH / SACCH（UC・秘話有無・通話種別・ID）・イベントログ保存
- **個人利用で音声復号まで有効化したい場合（任意・自己責任）**:
  ご自身でソースからビルドした `libmbe.dylib`（`mbelib` / `mbelib-neo`、ISC ライセンス）を以下のいずれかに配置すると、起動時またはアプリ内の **「libmbe 再検出」** ボタンで `dlopen` により自動ロードされ、D-STAR DV / C4FM DN、および **DCR の秘話なし（平文）通話**（`mbe_processAmbe3600x2450Framef` 経由、秘話 ON の通信はミュート維持）の音声合成が有効になります。
  - `~/Library/Application Support/SDR-Master/lib/libmbe.dylib`（推奨）
  - `/opt/homebrew/lib/libmbe.dylib`
  - `/opt/homebrew/opt/mbelib/lib/libmbe.dylib`
  - `/usr/local/lib/libmbe.dylib`
  - 環境変数 `SDRMASTER_MBELIB_PATH` で任意パスを指定

```bash
# 例: ご自身の環境で mbelib をローカルビルドして配置する場合
git clone https://github.com/szechyjs/mbelib.git
cd mbelib && mkdir build && cd build
cmake .. -DCMAKE_BUILD_TYPE=Release && make -j
mkdir -p "$HOME/Library/Application Support/SDR-Master/lib"
cp libmbe*.dylib "$HOME/Library/Application Support/SDR-Master/lib/libmbe.dylib"
```

> ※ `mbelib` のソースコード自体は ISC ライセンスですが、AMBE+2 アルゴリズムは地域によって特許保護期間内（米国等では 2028 年頃まで）です。ビルド・利用・再配布に伴う法的判断は各自の責任で行ってください。
