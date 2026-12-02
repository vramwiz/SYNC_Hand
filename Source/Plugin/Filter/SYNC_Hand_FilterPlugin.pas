unit SYNC_Hand_FilterPlugin;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// メディアオブジェクト「手の演出」の登録とインスタンスごとの描画資源を管理する。

interface

uses
  AviUtl2FilterTypes;

const
  HAND_REQUIRED_VERSION = 2011600;
  HAND_RELEASE_VERSION = '1.0.0';

// 初期化時にホストのバージョンを保持する。
procedure SetHandHostVersion(Version: Cardinal);
// DLL が所有する登録テーブルを返す。ホストは解放しない。
function GetHandFilterTable: PFILTER_PLUGIN_TABLE;

implementation

uses
  System.SysUtils, System.SyncObjs, System.Math,
  Winapi.Windows, System.UITypes, PluginFilterTable, Hand_Model, Hand_Pose, Hand_Renderer,
  Hand_PoseEditor;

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

  TPoseChoice = (pcBasic, pcFist, pcScissors, pcPaper, pcZero, pcOne, pcTwo,
    pcThree, pcFour, pcFive, pcThumbUp, pcIndex, pcMiddle, pcRing, pcLittle);

  TNailGloss = (ngAuto, ngMatte, ngSoft, ngStrong);

  THandPoseControls = record
    Pair, Presets, Stored: THandPosePair;
    Data: string;
    BeforeChoice, AfterChoice: Integer;
    Weight: Single;
    HasStored, UsesLegacy, UsesLegacyWeight: Boolean;
  end;

const
  EditedChoice = Ord(High(TPoseChoice))+1;
  // 選択肢は別々の値で保存し、同じ形は共通のポーズに対応させる。
  PoseByChoice: array[TPoseChoice] of THandPose = (
    hpOpen, hpFist, hpScissors, hpPaper, hpFist, hpIndex, hpScissors,
    hpThree, hpFour, hpPaper, hpThumbUp, hpIndex, hpMiddle, hpRing, hpLittle);

  PoseOptions: array[0..EditedChoice+1] of TFILTER_ITEM_SELECT_ITEM = (
    (Name:'基本'; Value:Ord(pcBasic)),
    (Name:'グー'; Value:Ord(pcFist)),
    (Name:'チョキ'; Value:Ord(pcScissors)),
    (Name:'パー'; Value:Ord(pcPaper)),
    (Name:'0'; Value:Ord(pcZero)),
    (Name:'1'; Value:Ord(pcOne)),
    (Name:'2'; Value:Ord(pcTwo)),
    (Name:'3'; Value:Ord(pcThree)),
    (Name:'4'; Value:Ord(pcFour)),
    (Name:'5'; Value:Ord(pcFive)),
    (Name:'親指（グッド）'; Value:Ord(pcThumbUp)),
    (Name:'人差し指'; Value:Ord(pcIndex)),
    (Name:'中指'; Value:Ord(pcMiddle)),
    (Name:'薬指'; Value:Ord(pcRing)),
    (Name:'小指'; Value:Ord(pcLittle)),
    (Name:'編集ポーズ'; Value:EditedChoice),
    (Name:nil; Value:0));

  GlossOptions: array[0..4] of TFILTER_ITEM_SELECT_ITEM = (
    (Name:'自動'; Value:Ord(ngAuto)), (Name:'なし'; Value:Ord(ngMatte)),
    (Name:'弱'; Value:Ord(ngSoft)), (Name:'強'; Value:Ord(ngStrong)),
    (Name:nil; Value:0));

  StyleOptions: array[0..3] of TFILTER_ITEM_SELECT_ITEM = (
    (Name:'リアル'; Value:Ord(hdsReal)), (Name:'イラスト'; Value:Ord(hdsIllustration)),
    (Name:'アニメ'; Value:Ord(hdsAnime)), (Name:nil; Value:0));

  SexOptions: array[0..2] of TFILTER_ITEM_SELECT_ITEM = (
    (Name:'男性'; Value:Ord(hsMale)), (Name:'女性'; Value:Ord(hsFemale)),
    (Name:nil; Value:0));

  AgeOptions: array[0..6] of TFILTER_ITEM_SELECT_ITEM = (
    (Name:'乳児'; Value:Ord(haInfant)), (Name:'幼児'; Value:Ord(haToddler)),
    (Name:'小学生'; Value:Ord(haGradeSchool)), (Name:'中高生'; Value:Ord(haTeen)),
    (Name:'成人'; Value:Ord(haAdult)), (Name:'高齢者'; Value:Ord(haSenior)),
    (Name:nil; Value:0));

var
  TableRegistered, CameraAPIAvailable: Boolean;
  BonesItem, MirrorItem: TFILTER_ITEM_CHECK;
  SkinItem, NailItem, CreaseItem, PalmCreaseItem, LegacySkinItem: TFILTER_ITEM_COLOR;
  LegacySkinRule, LegacyPoseRule, LegacyMixRule, EditDataRule: TFILTER_ITEM_HIDE_RULE;
  EditButton: TFILTER_ITEM_BUTTON;
  EditData: TFILTER_ITEM_STRING;
  MixItem, LegacyMixItem, NailGrowthItem, ArmLengthItem: TFILTER_ITEM_TRACK;
  BeforeItem, AfterItem, LegacyPoseItem, SexItem, AgeItem, StyleItem, GlossItem: TFILTER_ITEM_SELECT;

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
    on E: Exception do OutputDebugString(PWideChar(E.Message));
  end;
end;

procedure HandDestroy(EffectID: Int64; UserData: Pointer); cdecl;
begin
  try
    THandSession(UserData).Free;
  except
    on E: Exception do OutputDebugString(PWideChar(E.Message));
  end;
end;

function ReadColor(const Item: TFILTER_ITEM_COLOR): Cardinal;
begin
  Result := Cardinal(Item.R) shl 16 or Cardinal(Item.G) shl 8 or Item.B;
end;

procedure RegisterColor(var Item: TFILTER_ITEM_COLOR; Name: PWideChar; Color: Cardinal);
begin
  AddColor(Item,Name,Byte(Color and $FF),Byte((Color shr 8) and $FF),Byte((Color shr 16) and $FF));
end;

function PresetForChoice(Choice: Integer): THandPose;
begin
  if (Choice >= Ord(Low(TPoseChoice))) and (Choice <= Ord(High(TPoseChoice))) then
    Exit(PoseByChoice[TPoseChoice(Choice)]);
  Result := hpOpen;
end;

function ResolveEndpoint(Choice: Integer; HasStored: Boolean;
  const Stored: THandPoseState): THandPoseState;
begin
  if (Choice = EditedChoice) and HasStored then Exit(Stored);
  Result := PresetPose(PresetForChoice(Choice));
end;

function ReadPoseControls: THandPoseControls;
var
  Weight: Double;
begin
  Result := Default(THandPoseControls);
  if EditData.Value <> nil then Result.Data := EditData.Value;
  Result.HasStored := DecodeHandPoses(Result.Data,Result.Stored);
  Result.BeforeChoice := EnsureRange(BeforeItem.Value,Ord(pcBasic),EditedChoice);
  Result.AfterChoice := EnsureRange(AfterItem.Value,Ord(pcBasic),EditedChoice);
  // 新しい欄が既定値の既存プロジェクトでは、専用画面を閉じて引き継ぐまで従来の設定を読む。
  Result.UsesLegacy := (Result.BeforeChoice = Ord(pcBasic)) and
    (Result.AfterChoice = Ord(pcBasic)) and
    ((Result.HasStored and IsLegacyHandPoses(Result.Data)) or
      (not Result.HasStored and (LegacyPoseItem.Value <> Ord(pcBasic))));
  Weight := MixItem.Value;
  if Result.UsesLegacy then
  begin
    Result.Presets.BeforePose := PresetPose(PresetForChoice(LegacyPoseItem.Value));
    Result.Presets.AfterPose := Result.Presets.BeforePose;
    if Result.HasStored then Result.Pair := Result.Stored else Result.Pair := Result.Presets;
    Result.UsesLegacyWeight := Weight = 0;
    if Result.UsesLegacyWeight then Weight := LegacyMixItem.Value;
  end
  else
  begin
    Result.Pair.BeforePose := ResolveEndpoint(Result.BeforeChoice,Result.HasStored,Result.Stored.BeforePose);
    Result.Pair.AfterPose := ResolveEndpoint(Result.AfterChoice,Result.HasStored,Result.Stored.AfterPose);
    Result.Presets.BeforePose := PresetPose(Result.Pair.BeforePose.Preset);
    Result.Presets.AfterPose := PresetPose(Result.Pair.AfterPose.Preset);
  end;
  if IsNan(Weight) then Weight := 0;
  Result.Weight := EnsureRange(Weight,0.0,100.0)/100;
end;

function ReadOptions(const Poses: THandPoseControls): THandDrawOptions;
begin
  Result := Default(THandDrawOptions);
  Result.EditPoses := Poses.Pair;
  Result.PoseMix := Poses.Weight;
  Result.Pose := Poses.Pair.BeforePose.Preset;
  if Poses.Weight >= 1 then
  begin
    Result.Pose := Poses.Pair.AfterPose.Preset;
    Result.HasEdit := PoseHasOffsets(Poses.Pair.AfterPose);
  end
  else if (Poses.Weight <= 0) or CompareMem(@Poses.Pair.BeforePose,@Poses.Pair.AfterPose,SizeOf(THandPoseState)) then
    Result.HasEdit := PoseHasOffsets(Poses.Pair.BeforePose)
  else
    Result.HasEdit := True;
  Result.ShowBones := BonesItem.Value <> 0;
  if StyleItem.Value in [Ord(hdsIllustration),Ord(hdsAnime)] then
    Result.Style := THandDrawStyle(StyleItem.Value);
  Result.Mirrored := MirrorItem.Value <> 0;
  Result.ArmLength := DefaultArmLength;
  if not IsNan(ArmLengthItem.Value) then
    Result.ArmLength := EnsureRange(ArmLengthItem.Value,0.0,100.0);
  Result.Sex := hsMale;
  if SexItem.Value = Ord(hsFemale) then Result.Sex := hsFemale;
  Result.Age := haAdult;
  if (AgeItem.Value >= Ord(Low(THandAge))) and (AgeItem.Value <= Ord(High(THandAge))) then
    Result.Age := THandAge(AgeItem.Value);
  Result.Colors.Skin := ReadColor(SkinItem);
  // 旧プロジェクトの肌色は、新しい肌が既定値のときにだけ引き継ぐ。
  if Result.Colors.Skin = DefaultHandColor then
    Result.Colors.Skin := ReadColor(LegacySkinItem);
  Result.Colors.Nail := ReadColor(NailItem);
  case GlossItem.Value of
    Ord(ngAuto): if (Result.Sex = hsFemale) and (Result.Colors.Nail <> DefaultNailColor) then
      Result.NailGloss := 0.48;
    Ord(ngSoft): Result.NailGloss := 0.38;
    Ord(ngStrong): Result.NailGloss := 0.79;
  end;
  if not IsNan(NailGrowthItem.Value) then
    Result.NailGrowth := EnsureRange(NailGrowthItem.Value,0.0,100.0)/100;
  Result.Colors.Crease := ReadColor(CreaseItem);
  Result.Colors.PalmCrease := ReadColor(PalmCreaseItem);
end;

function HandProcVideo(Video: PFILTER_PROC_VIDEO): Byte; cdecl;
begin
  Result := 0; // DrawPoly が描画するため標準画像の二重出力を止める。
  if (Video = nil) or (Video^.Object_ = nil) or (Video^.UserData = nil) then Exit;
  try
    THandSession(Video^.UserData).Draw(Video,ReadOptions(ReadPoseControls));
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Hand render: '+E.Message));
  end;
end;

function ChoiceForPose(Previous: Integer; const Pose: THandPoseState): Integer;
var
  Choice: TPoseChoice;
begin
  if PoseHasOffsets(Pose) then Exit(EditedChoice);
  if (Previous <> EditedChoice) and (PresetForChoice(Previous) = Pose.Preset) then Exit(Previous);
  for Choice := Low(TPoseChoice) to High(TPoseChoice) do
    if PoseByChoice[Choice] = Pose.Preset then Exit(Ord(Choice));
  Result := Ord(pcBasic);
end;

// 閉じた編集画面の値を対象オブジェクトへ保存する。設定エラー時は適用済みの値を戻す。
procedure SavePoseControls(Edit: PEDIT_SECTION; Obj: OBJECT_HANDLE; Effect: LPCWSTR;
  const Controls: THandPoseControls; const Edited: THandPosePair);
type
  TSetting = record
    Name: PWideChar;
    Previous, Value: UTF8String;
  end;
var
  Changes: array[0..3] of TSetting;
  I, J, Count, Before, After: Integer;
  Stored: THandPosePair;
  LegacyWeight: UTF8String;

  function ReadSetting(Name: PWideChar; const Fallback: UTF8String): UTF8String;
  var
    Value: PAnsiChar;
  begin
    if Assigned(Edit^.GetObjectItemValue) then
    begin
      Value := Edit^.GetObjectItemValue(Obj,Effect,Name);
      if Value <> nil then Exit(UTF8String(Value));
    end;
    Result := Fallback;
  end;

  procedure Queue(Name: PWideChar; const Previous, Value: UTF8String);
  begin
    if Previous = Value then Exit;
    Changes[Count].Name := Name;
    Changes[Count].Previous := Previous;
    Changes[Count].Value := Value;
    Inc(Count);
  end;

  function WriteSetting(Name: PWideChar; Value: UTF8String): Boolean;
  begin
    if Value = '' then Value := #0;
    Result := Edit^.SetObjectItemValue(Obj,Effect,Name,PAnsiChar(Value));
  end;

begin
  Count := 0;
  Before := Controls.BeforeChoice;
  After := Controls.AfterChoice;
  if Controls.HasStored then Stored := Controls.Stored else Stored := Controls.Pair;
  if Controls.UsesLegacy or not CompareMem(@Edited.BeforePose,@Controls.Pair.BeforePose,SizeOf(THandPoseState)) then
  begin
    Before := ChoiceForPose(Before,Edited.BeforePose);
    Stored.BeforePose := Edited.BeforePose;
  end;
  if Controls.UsesLegacy or not CompareMem(@Edited.AfterPose,@Controls.Pair.AfterPose,SizeOf(THandPoseState)) then
  begin
    After := ChoiceForPose(After,Edited.AfterPose);
    Stored.AfterPose := Edited.AfterPose;
  end;
  Queue(EditData.Name,UTF8String(Controls.Data),UTF8String(EncodeHandPoses(Stored)));
  Queue(BeforeItem.Name,UTF8String(string(PoseOptions[Controls.BeforeChoice].Name)),
    UTF8String(string(PoseOptions[Before].Name)));
  Queue(AfterItem.Name,UTF8String(string(PoseOptions[Controls.AfterChoice].Name)),
    UTF8String(string(PoseOptions[After].Name)));
  if Controls.UsesLegacyWeight then
  begin
    LegacyWeight := ReadSetting(LegacyMixItem.Name,'');
    if (LegacyWeight = '') and (Controls.Weight > 0) then
      LegacyWeight := UTF8String(FloatToStr(Controls.Weight*100,TFormatSettings.Invariant));
    if LegacyWeight <> '' then Queue(MixItem.Name,ReadSetting(MixItem.Name,'0'),LegacyWeight);
  end;
  for I := 0 to Count-1 do
    if not WriteSetting(Changes[I].Name,Changes[I].Value) then
    begin
      for J := I-1 downto 0 do
        WriteSetting(Changes[J].Name,Changes[J].Previous);
      raise Exception.Create('編集したポーズを保存できませんでした。');
    end;
end;

procedure OpenPoseEditor(Edit: PEDIT_SECTION; Obj: OBJECT_HANDLE; Effect, Item: LPCWSTR); cdecl;
var
  Owner: HWND;
  Options: THandDrawOptions;
  Controls: THandPoseControls;
  Edited: THandPosePair;
  Form: THandPoseEditor;
begin
  Owner := GetActiveWindow;
  try
    if (Edit = nil) or (Obj = nil) or (Effect = nil) or
      not Assigned(Edit^.SetObjectItemValue) then Exit;
    // 設定ボタンの呼び出し時には、SDK により対象の各設定値が更新されている。
    Controls := ReadPoseControls;
    Options := ReadOptions(Controls);
    Form := THandPoseEditor.CreateEditor(Owner,Options,Controls.Pair,Controls.Presets,
      PoseOptions,PoseByChoice);
    try
      if Form.ShowModal <> mrOk then Exit;
      Edited := Form.Poses;
      if Controls.UsesLegacy or not CompareMem(@Controls.Pair,@Edited,SizeOf(Edited)) then
        SavePoseControls(Edit,Obj,Effect,Controls,Edited);
    finally
      Form.Free;
    end;
  except
    on E: Exception do MessageBox(Owner,PWideChar(E.Message),'手の演出 — ポーズ編集',MB_OK or MB_ICONERROR);
  end;
end;

function GetHandFilterTable: PFILTER_PLUGIN_TABLE;
begin
  Result := GetPluginTable;
  if TableRegistered then Exit;
  SetupPluginTable(FILTER_FLAG_VIDEO or FILTER_FLAG_INPUT or FILTER_FLAG_USERDATA,
    '手の演出','SYNC','手の演出 / SYNC_Hand v'+HAND_RELEASE_VERSION,HandProcVideo,nil);
  AddCheck(BonesItem,'ボーン表示',0);
  RegisterColor(SkinItem,'肌',DefaultHandColor);
  RegisterColor(NailItem,'爪',DefaultNailColor);
  AddTrack(NailGrowthItem,'爪の長さ',0,0,100,1);
  AddSelect(GlossItem,'爪の光沢',Ord(ngAuto),@GlossOptions[0]);
  RegisterColor(CreaseItem,'シワ',DefaultCreaseColor);
  RegisterColor(PalmCreaseItem,'手のひらのシワ',DefaultPalmCreaseColor);
  AddCheck(MirrorItem,'左右反転',0);
  AddTrack(ArmLengthItem,'腕の長さ',DefaultArmLength,0,100,1);
  AddSelect(SexItem,'性別',Ord(hsMale),@SexOptions[0]);
  AddSelect(AgeItem,'年齢',Ord(haAdult),@AgeOptions[0]);
  AddSelect(StyleItem,'描画スタイル',Ord(hdsReal),@StyleOptions[0]);
  AddSelect(BeforeItem,'ポーズ前',Ord(pcBasic),@PoseOptions[0]);
  AddSelect(AfterItem,'ポーズ後',Ord(pcBasic),@PoseOptions[0]);
  AddTrack(MixItem,'ポーズ変化',0,0,100,1);
  AddButton(EditButton,'ポーズを編集',OpenPoseEditor);
  AddString(EditData,'編集ポーズデータ','');
  AddAlwaysHideRule(EditDataRule,'編集ポーズデータ');
  AddSelect(LegacyPoseItem,'ポーズ',Ord(pcBasic),@PoseOptions[0]);
  AddAlwaysHideRule(LegacyPoseRule,'ポーズ');
  AddTrack(LegacyMixItem,'変化',0,0,100,0.1);
  AddAlwaysHideRule(LegacyMixRule,'変化');
  RegisterColor(LegacySkinItem,'手の色',DefaultHandColor);
  AddAlwaysHideRule(LegacySkinRule,'手の色');
  Result^.Func_Create := HandCreate;
  Result^.Func_Destroy := HandDestroy;
  TableRegistered := True;
end;

end.
