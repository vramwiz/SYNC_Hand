unit SYNC_Hand_FilterPlugin;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// メディアオブジェクト「手の演出」の登録とインスタンスごとの描画資源を管理する。

interface

uses
  AviUtl2FilterTypes;

const
  HAND_REQUIRED_VERSION = 2011600;

// 初期化時にホストのバージョンを保持する。
procedure SetHandHostVersion(Version: Cardinal);
// DLL が所有する登録テーブルを返す。ホストは解放しない。
function GetHandFilterTable: PFILTER_PLUGIN_TABLE;

implementation

uses
  System.SysUtils, System.SyncObjs, Winapi.Windows,
  PluginFilterTable, Hand_Renderer;

type
  THandSession = class
  private
    FLock: TCriticalSection;
    FRenderer: THandRenderer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions);
  end;

var
  TableRegistered, CameraAPIAvailable: Boolean;
  BonesItem, MirrorItem: TFILTER_ITEM_CHECK;
  ColorItem: TFILTER_ITEM_COLOR;

procedure SetHandHostVersion(Version: Cardinal);
begin
  CameraAPIAvailable := Version >= 2011700;
end;

constructor THandSession.Create;
begin
  inherited;
  FLock := TCriticalSection.Create;
  FRenderer := THandRenderer.Create;
end;

destructor THandSession.Destroy;
begin
  FRenderer.Free;
  FLock.Free;
  inherited;
end;

procedure THandSession.Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions);
begin
  FLock.Acquire;
  try
    FRenderer.Draw(Video,Options,CameraAPIAvailable);
  finally
    FLock.Release;
  end;
end;

function HandCreate(EffectID: Int64): Pointer; cdecl;
begin
  Result := nil;
  try
    Result := THandSession.Create;
  except
    // 失敗した場合はホストに userdata を渡さない。
  end;
end;

procedure HandDestroy(EffectID: Int64; UserData: Pointer); cdecl;
begin
  try
    THandSession(UserData).Free;
  except
    // Delphi 例外を DLL 境界から漏らさない。
  end;
end;

function HandProcVideo(Video: PFILTER_PROC_VIDEO): Byte; cdecl;
var
  Options: THandDrawOptions;
begin
  Result := 0; // DrawPoly が描画するため標準画像の二重出力を止める。
  if (Video = nil) or (Video^.Object_ = nil) or (Video^.UserData = nil) then Exit;
  try
    Options.ShowBones := BonesItem.Value <> 0;
    Options.Mirrored := MirrorItem.Value <> 0;
    Options.Color := Cardinal(ColorItem.R) shl 16 or Cardinal(ColorItem.G) shl 8 or ColorItem.B;
    THandSession(Video^.UserData).Draw(Video,Options);
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Hand render: '+E.Message));
  end;
end;

function GetHandFilterTable: PFILTER_PLUGIN_TABLE;
begin
  Result := GetPluginTable;
  if TableRegistered then Exit;
  SetupPluginTable(FILTER_FLAG_VIDEO or FILTER_FLAG_INPUT or FILTER_FLAG_USERDATA,
    '手の演出','SYNC','手の演出 / SYNC_Hand',HandProcVideo,nil);
  AddCheck(BonesItem,'ボーン表示',0);
  AddColor(ColorItem,'手の色',Byte(DefaultHandColor and $FF),
    Byte((DefaultHandColor shr 8) and $FF),Byte((DefaultHandColor shr 16) and $FF));
  AddCheck(MirrorItem,'左右反転',0);
  Result^.Func_Create := HandCreate;
  Result^.Func_Destroy := HandDestroy;
  TableRegistered := True;
end;

end.
