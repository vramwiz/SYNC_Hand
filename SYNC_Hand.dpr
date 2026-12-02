library SYNC_Hand;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// DLL の初期化・終了と AviUtl2 への登録テーブルを公開する。

{$ALIGN 8}

uses
  AviUtl2FilterTypes in 'Source\Lib\AviUtl2FilterTypes.pas',
  PluginFilterTable in 'Source\Lib\FilterTable\PluginFilterTable.pas',
  Hand_Mesh in 'Source\Common\Hand_Mesh.pas',
  Hand_Details in 'Source\Common\Hand_Details.pas',
  Hand_Model in 'Source\Common\Hand_Model.pas',
  Hand_Pose in 'Source\Common\Hand_Pose.pas',
  Hand_Renderer in 'Source\Common\Hand_Renderer.pas',
  SYNC_DarkPopupMenu in 'Source\Lib\SYNC_DarkPopupMenu.pas',
  Hand_PoseEditor in 'Source\Plugin\Filter\Hand_PoseEditor.pas',
  SYNC_Hand_FilterPlugin in 'Source\Plugin\Filter\SYNC_Hand_FilterPlugin.pas';

{$R *.res}

// 対応ホストで共有メッシュを準備する。成功時は1を返す。
function InitializePlugin(Version: Cardinal): Byte; cdecl;
begin
  Result := 0;
  if Version < HAND_REQUIRED_VERSION then Exit;
  try
    SetHandHostVersion(Version);
    GetHandFilterTable;
    PrepareHandRenderer;
    Result := 1;
  except
    ReleaseHandRenderer;
  end;
end;

// エフェクト破棄後に DLL 所有のメッシュを解放する。
procedure UninitializePlugin; cdecl;
begin
  ReleaseHandRenderer;
end;

function RequiredVersion: Cardinal; cdecl;
begin
  Result := HAND_REQUIRED_VERSION;
end;

// DLL が所有する登録テーブルを返す。取得失敗時は nil を返す。
function GetFilterPluginTable: PFILTER_PLUGIN_TABLE; cdecl;
begin
  Result := nil;
  try
    Result := GetHandFilterTable;
  except
    // 登録失敗は戻り値でホストへ伝える。
  end;
end;

exports
  RequiredVersion name 'RequiredVersion',
  InitializePlugin name 'InitializePlugin',
  UninitializePlugin name 'UninitializePlugin',
  GetFilterPluginTable name 'GetFilterPluginTable';

begin
end.
