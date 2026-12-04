# Robot AI Demo XAUUSD MT5 — versi 2.10

**Eksperimental untuk akun demo IDR dan mode hedging. Belum dikompilasi atau diuji di MT5. Tidak menjamin profit atau akurasi.**

- [Download ZIP dan panduan](Robot_AI_Demo_IDR_Fix_v210.zip)
- [Source EA](Robot_AI_Demo_IDR_Fix.mq5)
- [Panduan pemasangan](PANDUAN_AI_DEMO_FIX.txt)

Perbaikan menghapus pemakaian variabel `sell` di luar cakupan. Gunakan MetaEditor untuk kompilasi, Strategy Tester, kemudian akun demo. Model regresi logistik dilatih dari candle tanpa validasi profitabilitas. Target floating price P/L + swap tidak memperhitungkan komisi aktual dan tidak menjamin hasil penutupan.


## Versi 3.00: validasi sinyal demo

- [Download ZIP versi 3](Robot_AI_Validasi_Demo_v300.zip)
- [Source EA](Robot_AI_Validasi_Demo.mq5)
- [Panduan pengujian](PANDUAN_AI_VALIDASI.txt)

Eksperimen: model diuji pada arah candle tertutup di luar data latih. Angka ini bukan win rate trading dan tidak menjamin 80–90% akurasi atau profit. Belum dikompilasi, diuji MT5, ataupun divalidasi dengan data broker. Demo IDR hedging saja.


## Versi 4.00: target nominal demo

- [Download ZIP SL 50 ribu TP 200 ribu](Robot_AI_SL50_TP200_Demo_v400.zip)
- [Kode sumber EA](Robot_AI_SLTP_IDR_Demo.mq5)
- [Panduan](PANDUAN_SLTP_IDR.txt)

Demo IDR hedging. Nilai dapat dibagi dua posisi atau diterapkan per posisi; default dibagi dua. SL dan TP adalah estimasi harga, bukan jaminan kerugian maksimal atau profit bersih. Eksperimental dan belum dikompilasi atau diuji di MT5.


## Versi 5.00: SL dan TP adaptif

- [Download ZIP AI Adaptif](Robot_AI_Adaptif_Demo_v500.zip)
- [Kode sumber EA](Robot_AI_Adaptif_Demo.mq5)
- [Panduan](PANDUAN_AI_ADAPTIF.txt)

Demo IDR hedging: SL/TP adaptif memakai ATR dan skor model eksperimental, tanpa jaminan win rate. Batas nominal 50 ribu nonaktif secara default; risiko default 0,5% per posisi adalah perkiraan. Belum dikompilasi atau diuji di MT5/broker.


## Versi 6.00: EMA fallback + AI demo

- [Download ZIP Hybrid](Robot_Hybrid_EMA_AI_Demo_v600.zip)
- [Kode sumber EA](Robot_Hybrid_EMA_AI_Demo.mq5)
- [Panduan](PANDUAN_HYBRID_DEMO.txt)

Demo IDR hedging. Jika model AI tidak lolos validasi dengan sampel cukup, EA dapat memakai sinyal EMA 9/21 sebagai fallback; EMA bukan AI. Tidak menjamin order, akurasi, profit atau win rate. Source belum dikompilasi atau diuji di MT5/broker.


## Varian uji 5.10: satu percobaan per candle

- [Download ZIP varian uji](Robot_AI_Adaptif_OneBar_Demo_v510.zip)
- [Kode EA](Robot_AI_Adaptif_OneBar_Demo.mq5)
- [Panduan perbandingan](PANDUAN_UJI_ONE_BAR.txt)

Eksperimen yang membatasi satu percobaan entry pasangan per candle untuk diuji terhadap v5.00. Bukan jaminan hasil lebih baik. Source belum dikompilasi atau diuji di MT5; demo IDR hedging saja.


## Versi 7.00: demo fixed lot dan leverage akun

- [Download ZIP 0.05 x 2 / 1:2000](Robot_AI_005_2000_Demo_v700.zip)
- [Kode EA](Robot_AI_005_2000_Demo.mq5)
- [Panduan dan risiko](PANDUAN_DEMO_005_2000.txt)

Demo IDR hedging, lot 0.05 per posisi, tanpa batas rugi nominal. EA memeriksa leverage akun yang dilaporkan MT5 1:2000 tetapi tidak mengubahnya; margin efektif broker bisa berbeda. ML eksperimental dengan EMA fallback; tidak ada jaminan profit, akurasi, atau eksekusi. Belum dikompilasi dan diuji di MT5/broker.


## Versi 8.00: varian demo uji filter tren

- [Download ZIP Trend](Robot_AI_005_Trend_Demo_v800.zip)
- [Kode sumber EA](Robot_AI_005_Trend_Demo.mq5)
- [Panduan pengujian](PANDUAN_UJI_TREND.txt)

Versi uji menambah konfirmasi EMA M15 dan satu percobaan pasangan per candle. Belum dikompilasi atau diuji, belum terbukti memperbaiki net profit. Demo IDR hedging; 0,05 lot per posisi, 1:2000 pada akun, tanpa batas loss nominal. Tidak ada jaminan profit, akurasi, atau batas kerugian.


## Versi 9.00: varian demo reset harian

- [Download ZIP reset harian](Robot_AI_Trend_Harian_Demo_v900.zip)
- [Kode sumber EA](Robot_AI_Trend_Harian_Demo.mq5)
- [Panduan perbandingan](PANDUAN_UJI_RESET_HARIAN.txt)

Diuji dari dugaan batas percobaan V8 menahan entry hari berikutnya. Counter dapat reset berdasarkan tanggal server; bukan batas kerugian atau target profit. Belum dikompilasi atau backtest di MT5, tidak menjamin profit atau hasil harian. Hanya demo IDR hedging dengan 1:2000.
