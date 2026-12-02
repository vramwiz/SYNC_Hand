# SYNC_Hand の配布 ZIP

`make_release_zip.bat` は指定した AUF2 と説明書、見本画像、ライセンスを `SYNC_Hand.zip` にまとめます。同時に `SYNC_Hand.catalog.json` の最新バージョンに実物の XXH3-128 を記録します。

既定の参照先は `C:\ProgramData\aviutl2\Plugin\SYNC_Hand` です。ハッシュ計算には [xxHash 公式 v0.8.4 の Windows 版](https://github.com/Cyan4973/xxHash/releases/tag/v0.8.4)の `xxhsum.exe` を使います。PATH 上、または `Win64\Dependencies\xxHash-0.8.4` に置けます。

```bat
Setup\make_release_zip.bat
Setup\make_release_zip.bat -ReleaseDirectory "D:\Release\SYNC_Hand" -XxhsumPath "D:\Tools\xxhsum.exe"
```

公開時は同じバージョンの GitHub リリースに `SYNC_Hand.zip` と `SYNC_Hand.catalog.json` を添付します。インストールとアンインストールは製品専用の `SYNC_Hand` フォルダを対象にします。
