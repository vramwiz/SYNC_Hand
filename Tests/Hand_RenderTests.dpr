program Hand_RenderTests;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 本番 AUF2 をテストホストで読み込み、描画に使う頂点と設定の受け渡しを検査する。

{$APPTYPE CONSOLE}
{$POINTERMATH ON}

uses
  System.SysUtils, System.Classes, System.Hash, System.Math, Winapi.Windows,
  AviUtl2FilterTypes in '..\Source\Lib\AviUtl2FilterTypes.pas',
  Hand_Mesh in '..\Source\Common\Hand_Mesh.pas',
  Hand_Details in '..\Source\Common\Hand_Details.pas',
  Hand_Model in '..\Source\Common\Hand_Model.pas',
  Hand_Pose in '..\Source\Common\Hand_Pose.pas',
  Hand_ModelTests in 'Hand_ModelTests.pas';

type
  TRequiredVersion = function: Cardinal; cdecl;
  TInitializePlugin = function(Version: Cardinal): Byte; cdecl;
  TUninitializePlugin = procedure; cdecl;
  TGetFilterPluginTable = function: PFILTER_PLUGIN_TABLE; cdecl;
  PDrawVertex = ^TVertexColorNorm;
  PUnlitVertex = ^TVertexColor;
  PSelectOption = ^TFILTER_ITEM_SELECT_ITEM;
  PHideRule = ^TFILTER_ITEM_HIDE_RULE;

var
  SkinBuffer, BonesBuffer, IllustrationBuffer: TMemoryStream;
  Obj: TOBJECT_INFO;
  Output: TOBJECT_IMAGE_PARAM;
  Video: TFILTER_PROC_VIDEO;
  CameraMode, CameraQueries, SkinCount, BoneCount, OutlineCount, DrawCalls: Integer;
  ExpectedSkinCount: Integer;
  VariantSkinCount: THandVariantSkinCounts;
  ExpectedSize, ExpectedArmLength: Single;
  PreviousDepth: Single;
  ViewAxis: TVec3;
  HasImage, HasAnchor, Cull, CameraModeActive, ExpectBones, ExpectOutline, FailDraw: Boolean;

procedure SetImage(Pixel: PPIXEL_RGBA; Width, Height: Integer); cdecl;
begin
  HasImage := (Pixel <> nil) and (Width = 1) and (Height = 1) and (Pixel^.A = 255);
end;

procedure SetAnchor(Width, Height: Integer); cdecl;
begin
  HasAnchor := (Width = Round(HandAnchorWidth*ExpectedSize)) and
    (Height = Round(HandArmAnchorHeight(ExpectedArmLength)*ExpectedSize));
end;

procedure SetCull(Value: Boolean); cdecl;
begin
  Cull := Value;
end;

function GetCamera: Integer; cdecl;
begin
  Inc(CameraQueries);
  Result := CameraMode;
end;

function GetOutput(Handle: OBJECT_HANDLE; Offset: Double;
  Param: POBJECT_IMAGE_PARAM; Size: Integer): Boolean; cdecl;
begin
  Result := (Handle = nil) and (Offset = 0) and (Size = SizeOf(Output));
  if Result then Param^ := Output;
end;

function DrawPoly(Format: Integer; Vertices: Pointer; Count: Integer; Resource: LPCWSTR): Boolean; cdecl;
var
  V: PDrawVertex;
  Unlit: PUnlitVertex;
  Sample: TVertexColorNorm;
  Center: TVec3;
  IsOutline: Boolean;
  Depth: Single;
  I, J: Integer;
begin
  Inc(DrawCalls);
  Check(HasImage and HasAnchor and Cull,'Draw state');
  Check((Resource = nil) and (Vertices <> nil) and (Count > 0) and
    (Count mod 3 = 0) and (Count <= 12288),'Polygon ABI');
  if (Format = VERTEX_TRIANGLE_COLOR) and ExpectOutline then
  begin
    Unlit := Vertices;
    Sample := Default(TVertexColorNorm);
    for I := 0 to Count div 3-1 do
    begin
      IsOutline := (Unlit^.R = 0) and (Unlit^.G = 0) and (Unlit^.B = 0);
      if IsOutline then Inc(OutlineCount,3) else Inc(SkinCount,3);
      if CameraModeActive and ExpectBones then
      begin
        Check(BoneCount > 0,'Illustrated camera draws bones before the layers');
        Check((Unlit^.A > 0) and (Unlit^.A < 1),'Illustrated camera layers remain translucent over bones');
      end
      else Check(Unlit^.A = 1,'Illustrated layers are opaque');
      if not CameraModeActive then
      begin
        Center := Vec((Unlit^.X+(Unlit+1)^.X+(Unlit+2)^.X)/3,
          (Unlit^.Y+(Unlit+1)^.Y+(Unlit+2)^.Y)/3,(Unlit^.Z+(Unlit+1)^.Z+(Unlit+2)^.Z)/3);
        Depth := Dot(Center,ViewAxis);
        Check(Depth <= PreviousDepth+0.0002,'Illustration layers are sorted together');
        PreviousDepth := Depth;
      end;
      for J := 1 to 3 do
      begin
        Move(Unlit^,Sample,SizeOf(TVertexColor));
        IllustrationBuffer.WriteBuffer(Sample,SizeOf(Sample));
        if not IsOutline then SkinBuffer.WriteBuffer(Sample,SizeOf(Sample));
        Inc(Unlit);
      end;
    end;
    Exit(not FailDraw);
  end;
  Check(Format = VERTEX_TRIANGLE_COLOR_NORM,'Lit polygon ABI');
  V := Vertices;
  if ExpectBones and ((CameraModeActive and (DrawCalls = 1)) or
    (not CameraModeActive and (SkinCount = ExpectedSkinCount))) then
  begin
    Check(V^.R > 2*V^.G,'High contrast bone color');
    Check((SkinCount = 0) = CameraModeActive,'Bone pass order');
    Inc(BoneCount,Count);
    BonesBuffer.WriteBuffer(Vertices^,Count*SizeOf(TVertexColorNorm));
  end
  else
  begin
    if CameraModeActive and ExpectBones then
      Check((BoneCount > 0) and (V^.A < 1),'Translucent camera skin over bones')
    else
      Check(V^.A = 1,'Opaque skin');
    Inc(SkinCount,Count);
    SkinBuffer.WriteBuffer(Vertices^,Count*SizeOf(TVertexColorNorm));
    if not CameraModeActive then
      for I := 0 to Count div 3-1 do
      begin
        Center := Vec((V^.X+(V+1)^.X+(V+2)^.X)/3,
          (V^.Y+(V+1)^.Y+(V+2)^.Y)/3,(V^.Z+(V+1)^.Z+(V+2)^.Z)/3);
        Depth := Dot(Center,ViewAxis);
        Check(Depth <= PreviousDepth+0.0002,'Skin depth order');
        PreviousDepth := Depth;
        Inc(V,3);
      end;
  end;
  Result := not FailDraw;
end;


function Snapshot(Stream: TMemoryStream): TArray<TVertexColorNorm>;
begin
  SetLength(Result,Stream.Size div SizeOf(TVertexColorNorm));
  if Stream.Size > 0 then Move(Stream.Memory^,Result[0],Stream.Size);
end;

procedure CompareGeometry(const A, B: TArray<TVertexColorNorm>; Mirrored: Boolean);
var
  I, J: Integer;
  Sign: Single;
begin
  Check(Length(A) = Length(B),'Equal vertex counts');
  Sign := 1;
  if Mirrored then Sign := -1;
  for I := 0 to High(A) do
  begin
    J := I;
    if Mirrored then
      case I mod 3 of
        1: Inc(J);
        2: Dec(J);
      end;
    Check((A[I].X*Sign = B[J].X) and (A[I].Y = B[J].Y) and (A[I].Z = B[J].Z) and
      (A[I].NX*Sign = B[J].NX) and (A[I].NY = B[J].NY) and (A[I].NZ = B[J].NZ),
      'Coordinates and outward normals preserved');
  end;
end;

procedure SavePreview(const Name: string; IncludeSkin: Boolean = True);
var
  Folder: string;
begin
  Folder := ParamStr(2);
  if (Folder = '') or ((ParamCount >= 3) and (Pos(ParamStr(3),Name) <> 1)) then Exit;
  if IncludeSkin then
    if ExpectOutline then
      IllustrationBuffer.SaveToFile(IncludeTrailingPathDelimiter(Folder)+Name+'.skin.bin')
    else
      SkinBuffer.SaveToFile(IncludeTrailingPathDelimiter(Folder)+Name+'.skin.bin');
  if BonesBuffer.Size > 0 then
    BonesBuffer.SaveToFile(IncludeTrailingPathDelimiter(Folder)+Name+'.bones.bin');
end;

procedure CheckPlugin(const LibraryPath: string);
var
  Dll: HMODULE;
  RequiredVersion: TRequiredVersion;
  InitializePlugin: TInitializePlugin;
  UninitializePlugin: TUninitializePlugin;
  GetFilterPluginTable: TGetFilterPluginTable;
  Table: PFILTER_PLUGIN_TABLE;
  BonesItem, MirrorItem: PFILTER_ITEM_CHECK;
  ColorItem, NailItem, CreaseItem, PalmCreaseItem, LegacyColorItem: PFILTER_ITEM_COLOR;
  DefaultColorItem, DefaultNailItem, DefaultCreaseItem, DefaultPalmCreaseItem,
    DefaultLegacyItem: TFILTER_ITEM_COLOR;
  Items: PPointer;
  PoseItem, AfterPoseItem, LegacyPoseItem, SexItem, AgeItem, StyleItem, GlossItem: PFILTER_ITEM_SELECT;
  PoseList: PSelectOption;
  EditorButton: PFILTER_ITEM_BUTTON;
  BlendItem, LegacyBlendItem, NailGrowthItem, ArmLengthItem: PFILTER_ITEM_TRACK;
  PoseDataItem: PFILTER_ITEM_STRING;
  RightSkin, RightBones, OtherSkin: TArray<TVertexColorNorm>;

  procedure Draw(ShowBones: Boolean);
  begin
    SkinBuffer.Size := 0;
    BonesBuffer.Size := 0;
    IllustrationBuffer.Size := 0;
    OutlineCount := 0;
    ExpectOutline := StyleItem^.Value in [1,2];
    HasImage := False;
    HasAnchor := False;
    SkinCount := 0;
    BoneCount := 0;
    CameraQueries := 0;
    DrawCalls := 0;
    PreviousDepth := MaxSingle;
    ExpectBones := ShowBones;
    BonesItem^.Value := Ord(ShowBones);
    Check(Table^.Func_Proc_Video(@Video) = 0,'No regular image draw');
    Check(HasImage and HasAnchor and not Cull,'Host draw state restored');
    if FailDraw then Check(DrawCalls = 1,'Stop after failed submission')
    else if Output.Alpha <= 0 then Check(DrawCalls = 0,'Fully transparent')
    else
    begin
      Check((SkinCount = ExpectedSkinCount) and ((BoneCount > 0) = ShowBones),'Model and bone passes');
      if ExpectOutline then Check(OutlineCount = ExpectedSkinCount,'Illustration includes a black hull')
      else Check(OutlineCount = 0,'Real style does not send an outline');
    end;
  end;

  procedure CheckPresetDraws;
  const
    Choices: array[THandPose] of Integer = (0,1,2,3,5,7,8,10,12,13,14);
    PoseFiles: array[THandPose] of string = ('right','fist','scissors','paper','index',
      'three','four','thumb','middle','ring','little');
    AliasChoice: array[hpFist..hpIndex] of Integer = (4,6,9,11);
  var
    Skin, Bones, Alternate: TArray<TVertexColorNorm>;
    Pose, Prior: THandPose;
    Digests: array[THandPose] of string;
    Alias: Integer;
  begin
    for Pose := Low(THandPose) to High(THandPose) do
    begin
      PoseItem^.Value := Choices[Pose];
      Draw(False);
      Skin := Snapshot(SkinBuffer);
      SkinBuffer.Position := 0;
      Digests[Pose] := THashSHA2.GetHashString(SkinBuffer);
      for Prior := Low(THandPose) to High(THandPose) do
      begin
        if Prior = Pose then Break;
        Check(Digests[Pose] <> Digests[Prior],'Unique preset has distinct output');
      end;
      if Pose <> hpMiddle then SavePreview(PoseFiles[Pose]);

      Draw(True);
      CompareGeometry(Skin,Snapshot(SkinBuffer),False);
      Alternate := Snapshot(SkinBuffer);
      Bones := Snapshot(BonesBuffer);
      if Pose <> hpMiddle then SavePreview(PoseFiles[Pose]+'-bones',False);

      if Pose in [hpFist,hpScissors,hpPaper,hpIndex] then
      begin
        Alias := AliasChoice[Pose];
        PoseItem^.Value := Alias;
        Draw(True);
        Check((SkinBuffer.Size = Length(Alternate)*SizeOf(TVertexColorNorm)) and
          (BonesBuffer.Size = Length(Bones)*SizeOf(TVertexColorNorm)) and
          CompareMem(SkinBuffer.Memory,@Alternate[0],SkinBuffer.Size) and
          CompareMem(BonesBuffer.Memory,@Bones[0],BonesBuffer.Size),'Alias has identical skin and bones');
      end;

      MirrorItem^.Value := 1;
      Draw(True);
      CompareGeometry(Skin,Snapshot(SkinBuffer),True);
      CompareGeometry(Bones,Snapshot(BonesBuffer),True);
      MirrorItem^.Value := 0;
    end;
  end;

  procedure CheckAppearanceDraws;
  const
    Choices: array[THandPose] of Integer = (0,1,2,3,5,7,8,10,12,13,14);
    Names: array[THandPose] of string = ('open','fist','scissors','paper','index',
      'three','four','thumb','middle','ring','little');
  var
    Age: THandAge;
    Sex: THandSex;
    Pose: THandPose;
    Shape: THandProportions;
    Skin, Bones: TArray<TVertexColorNorm>;
    Prefix: string;
  begin
    for Sex := Low(THandSex) to High(THandSex) do
      for Age := Low(THandAge) to High(THandAge) do
      begin
        SexItem^.Value := Ord(Sex);
        AgeItem^.Value := Ord(Age);
        Shape := HandProportions(Age,Sex);
        ExpectedSize := Shape.Size;
        ExpectedSkinCount := VariantSkinCount[Age,Sex];
        Prefix := Format('age%d-sex%d-',[Ord(Age),Ord(Sex)]);
        for Pose := Low(THandPose) to High(THandPose) do
        begin
          PoseItem^.Value := Choices[Pose];
          Draw(False);
          if (Pose = hpOpen) or (Age in [haInfant,haToddler]) or
            ((Age in [haAdult,haSenior]) and (Pose in [hpFist,hpScissors,hpPaper,hpIndex])) then
            SavePreview(Prefix+Names[Pose]);
          if Pose = hpOpen then
          begin
            Skin := Snapshot(SkinBuffer);
            if (Age = haAdult) and (Sex = hsFemale) then
              Check(InRange(Skin[0].G-RightSkin[0].G,0.04,0.11),'Default female skin color is moderately lighter');
            Draw(True);
            CompareGeometry(Skin,Snapshot(SkinBuffer),False);
            Bones := Snapshot(BonesBuffer);
            SavePreview(Prefix+'open-bones',False);
            MirrorItem^.Value := 1;
            Draw(True);
            CompareGeometry(Skin,Snapshot(SkinBuffer),True);
            CompareGeometry(Bones,Snapshot(BonesBuffer),True);
            MirrorItem^.Value := 0;
          end;
        end;
      end;
    AgeItem^.Value := Ord(haAdult);
    SexItem^.Value := Ord(hsMale);
    PoseItem^.Value := Ord(hpOpen);
    ExpectedSize := 1;
    ExpectedSkinCount := VariantSkinCount[haAdult,hsMale];
    Draw(False);
    Skin := Snapshot(SkinBuffer);
    Check(CompareMem(@Skin[0],@RightSkin[0],Length(Skin)*SizeOf(TVertexColorNorm)),
      'Returning to adult male restores exact output');
  end;

  procedure CheckDrawingStyles;
  var
    RealSkin, IllustrSkin, AnimeSkin, Bones, Outline: TArray<TVertexColorNorm>;
    Age: THandAge;
    Sex: THandSex;
    I, Choice, Style, FlatCount: Integer;
    ColorsChanged: Boolean;
  begin
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    Draw(False);
    RealSkin := Snapshot(SkinBuffer);
    SavePreview('style-real-open');
    StyleItem^.Value := 1;
    Draw(False);
    IllustrSkin := Snapshot(SkinBuffer);
    Check(Length(IllustrSkin) = Length(RealSkin),'Both styles share one surface');
    ColorsChanged := False;
    for I := 0 to High(RealSkin) do
    begin
      Check((IllustrSkin[I].X = RealSkin[I].X) and (IllustrSkin[I].Y = RealSkin[I].Y) and
        (IllustrSkin[I].Z = RealSkin[I].Z),'Illustration changes no body vertex positions');
      if Abs(IllustrSkin[I].G-RealSkin[I].G) > 0.01 then ColorsChanged := True;
    end;
    Check(ColorsChanged,'Illustration has its own lighting');
    SavePreview('style-illustration-open');
    SetLength(Outline,OutlineCount);
    Move(IllustrationBuffer.Memory^,Outline[0],Length(Outline)*SizeOf(TVertexColorNorm));

    StyleItem^.Value := 2;
    Draw(False);
    AnimeSkin := Snapshot(SkinBuffer);
    CompareGeometry(IllustrSkin,AnimeSkin,False);
    Check(CompareMem(IllustrationBuffer.Memory,@Outline[0],Length(Outline)*SizeOf(TVertexColorNorm)),
      'Anime uses the exact illustration outline');
    FlatCount := 0;
    for I := 0 to High(AnimeSkin) do
      if AnimeSkin[I].Y > 155 then
      begin
        Check(SameValue(AnimeSkin[I].R,$ED/255,1E-6) and SameValue(AnimeSkin[I].G,$B8/255,1E-6) and
          SameValue(AnimeSkin[I].B,$9F/255,1E-6),'Anime skin color is independent of the light direction');
        Inc(FlatCount);
      end;
    Check(FlatCount > 1000,'Anime exposes a broad flat skin area');
    SavePreview('style-anime-open');
    Draw(True);
    Bones := Snapshot(BonesBuffer);
    StyleItem^.Value := 0;
    Draw(True);
    CompareGeometry(Bones,Snapshot(BonesBuffer),False);
    Draw(False);
    Check(CompareMem(SkinBuffer.Memory,@RealSkin[0],SkinBuffer.Size),'Switching styles restores real output exactly');

    StyleItem^.Value := 2;
    MirrorItem^.Value := 1;
    Draw(False);
    CompareGeometry(AnimeSkin,Snapshot(SkinBuffer),True);
    MirrorItem^.Value := 0;
    CameraMode := 0;
    CameraModeActive := False;
    Obj.Flag := 0;
    Output.RY := 36;
    ViewAxis := Vec(-Sin(DegToRad(36)),0,Cos(DegToRad(36)));
    PoseItem^.Value := Ord(hpFist);
    StyleItem^.Value := 1;
    Draw(True);
    SavePreview('style-illustration-fist');
    AfterPoseItem^.Value := Ord(hpScissors);
    BlendItem^.Value := 47;
    NailGrowthItem^.Value := 100;
    Draw(False);
    SavePreview('style-illustration-blend');
    StyleItem^.Value := 2;
    Draw(False);
    SavePreview('style-anime-blend');
    NailGrowthItem^.Value := 0;
    BlendItem^.Value := 0;
    AfterPoseItem^.Value := Ord(hpOpen);
    for Style := 1 to 2 do
    begin
      StyleItem^.Value := Style;
      for Choice := 0 to 14 do
      begin
        PoseItem^.Value := Choice;
        Output.RY := 15+Choice*17;
        ViewAxis := Vec(-Sin(DegToRad(Output.RY)),0,Cos(DegToRad(Output.RY)));
        Draw(False);
      end;
    end;

    // 各形状の基準・握りをカメラ付きの描画と同じ頂点形式で確認する。
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    for Sex := Low(THandSex) to High(THandSex) do
      for Age := Low(THandAge) to High(THandAge) do
      begin
        AgeItem^.Value := Ord(Age);
        SexItem^.Value := Ord(Sex);
        ExpectedSize := HandProportions(Age,Sex).Size;
        ExpectedSkinCount := VariantSkinCount[Age,Sex];
        PoseItem^.Value := Ord(hpOpen);
        Draw(False);
        if (Age = haSenior) and (Sex = hsFemale) then SavePreview('style-anime-senior');
        PoseItem^.Value := Ord(hpFist);
        Draw(False);
      end;
    StyleItem^.Value := 0;
    AgeItem^.Value := Ord(haAdult);
    SexItem^.Value := Ord(hsMale);
    ExpectedSize := 1;
    ExpectedSkinCount := VariantSkinCount[haAdult,hsMale];
    PoseItem^.Value := Ord(hpOpen);
  end;

  procedure CheckNailGrowthDraws;
  var
    Sex: THandSex;
    LengthValue: Integer;
    Zero, Extended: TArray<TVertexColorNorm>;
    Prefix: string;
  begin
    PoseItem^.Value := Ord(hpOpen);
    AgeItem^.Value := Ord(haAdult);
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    for Sex := Low(THandSex) to High(THandSex) do
    begin
      SexItem^.Value := Ord(Sex);
      ExpectedSize := HandProportions(haAdult,Sex).Size;
      ExpectedSkinCount := VariantSkinCount[haAdult,Sex];
      Prefix := Format('nails-sex%d-',[Ord(Sex)]);
      NailGrowthItem^.Value := 0;
      Draw(False);
      Zero := Snapshot(SkinBuffer);
      SavePreview(Prefix+'0');
      for LengthValue in [50,100] do
      begin
        NailGrowthItem^.Value := LengthValue;
        Draw(False);
        Check(not CompareMem(SkinBuffer.Memory,@Zero[0],SkinBuffer.Size),
          'Nail length changes the submitted image');
        SavePreview(Prefix+IntToStr(LengthValue));
      end;
      Extended := Snapshot(SkinBuffer);
      MirrorItem^.Value := 1;
      Draw(False);
      CompareGeometry(Extended,Snapshot(SkinBuffer),True);
      MirrorItem^.Value := 0;
      NailGrowthItem^.Value := 0;
      Draw(False);
      Check(CompareMem(SkinBuffer.Memory,@Zero[0],SkinBuffer.Size),'Drawing at zero restores the cached default');
    end;
    SexItem^.Value := Ord(hsMale);
    ExpectedSize := 1;
    ExpectedSkinCount := VariantSkinCount[haAdult,hsMale];
  end;

  procedure CheckArmLengthDraws;
  var
    LengthValue: Integer;
    Standard, Altered: TArray<TVertexColorNorm>;
    V: TVertexColorNorm;
    MaxY: Single;
  begin
    Draw(True);
    Standard := Snapshot(SkinBuffer);
    for LengthValue in [0,100] do
    begin
      ExpectedArmLength := LengthValue;
      ArmLengthItem^.Value := LengthValue;
      Draw(True);
      Altered := Snapshot(SkinBuffer);
      MaxY := 0;
      for V in Altered do MaxY := Max(MaxY,V.Y);
      if LengthValue = 0 then Check(MaxY < 126,'Zero arm length draws only the hand')
      else Check(MaxY > 465,'Full arm length reaches the elbow');
      MirrorItem^.Value := 1;
      Draw(True);
      CompareGeometry(Altered,Snapshot(SkinBuffer),True);
      MirrorItem^.Value := 0;
    end;
    ExpectedArmLength := DefaultArmLength;
    ArmLengthItem^.Value := DefaultArmLength;
    Draw(True);
    Check(CompareMem(SkinBuffer.Memory,@Standard[0],SkinBuffer.Size),'Default arm length restores standard drawing');
  end;

  procedure CheckNailGlossDraws;
  var
    Style, Changed: Integer;
    Sex: THandSex;
    Matte, Polished: TArray<TVertexColorNorm>;
    Peak, AutoPeak: Single;

    function GlossAmount: Single;
    var I: Integer;
    begin
      Polished := Snapshot(SkinBuffer);
      CompareGeometry(Matte,Polished,False);
      Changed := 0;
      Result := 0;
      for I := 0 to High(Polished) do
        if Polished[I].G > Matte[I].G+0.0001 then
        begin
          Inc(Changed);
          Result := Max(Result,Polished[I].G-Matte[I].G);
          Check(Polished[I].Y < 60,'Gloss affects only the nail area');
        end;
      Check(Changed < Length(Matte) div 20,'Gloss is localized');
    end;

  begin
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    PoseItem^.Value := Ord(hpOpen);
    AgeItem^.Value := Ord(haAdult);
    NailItem^.R := $8B;
    NailItem^.G := $22;
    NailItem^.B := $41;
    for Style := 0 to 2 do
    begin
      StyleItem^.Value := Style;
      for Sex := Low(THandSex) to High(THandSex) do
      begin
        SexItem^.Value := Ord(Sex);
        ExpectedSize := HandProportions(haAdult,Sex).Size;
        ExpectedSkinCount := VariantSkinCount[haAdult,Sex];
        GlossItem^.Value := 1;
        Draw(False);
        Matte := Snapshot(SkinBuffer);
        if (Style = 2) and (Sex = hsFemale) then SavePreview('style-polish-matte');
        GlossItem^.Value := 0;
        Draw(False);
        AutoPeak := GlossAmount;
        if Sex = hsFemale then
          Check((AutoPeak > 0.08) and (Changed > 15),'Female automatic gloss is visible on colored nails')
        else
          Check(CompareMem(@Matte[0],SkinBuffer.Memory,SkinBuffer.Size),'Male automatic gloss preserves the original look');
        if (Style = 2) and (Sex = hsFemale) then SavePreview('style-polish-auto');
        GlossItem^.Value := 3;
        Draw(False);
        Peak := GlossAmount;
        Check(Peak > AutoPeak+0.06,'Both sexes can increase nail gloss');
        if (Style = 2) and (Sex = hsFemale) then SavePreview('style-polish-strong');
      end;
    end;
    GlossItem^.Value := 0;
    NailItem^ := DefaultNailItem;
    StyleItem^.Value := 0;
    SexItem^.Value := Ord(hsMale);
    ExpectedSize := 1;
    ExpectedSkinCount := VariantSkinCount[haAdult,hsMale];
  end;

  procedure CheckPalmColor;
  var
    Age: THandAge;
    Original, Tinted: TArray<TVertexColorNorm>;
    I, Changes: Integer;
    Delta, MaxDelta: Single;
  begin
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    PoseItem^.Value := 0;
    MirrorItem^.Value := 0;
    SexItem^.Value := Ord(hsMale);
    for Age := haAdult to haSenior do
    begin
      AgeItem^.Value := Ord(Age);
      ExpectedSize := HandProportions(Age,hsMale).Size;
      ExpectedSkinCount := VariantSkinCount[Age,hsMale];
      Draw(False);
      Original := Snapshot(SkinBuffer);
      PalmCreaseItem^.R := 28;
      PalmCreaseItem^.G := 250;
      PalmCreaseItem^.B := 52;
      Draw(False);
      Tinted := Snapshot(SkinBuffer);
      CompareGeometry(Original,Tinted,False);
      MaxDelta := 0;
      Changes := 0;
      for I := 0 to High(Tinted) do
      begin
        Delta := Abs(Tinted[I].R-Original[I].R)+Abs(Tinted[I].G-Original[I].G)+
          Abs(Tinted[I].B-Original[I].B);
        if Delta < 0.001 then Continue;
        Inc(Changes);
        MaxDelta := Max(MaxDelta,Delta);
        Check(Tinted[I].NZ > 0.17,'Palm color leaves the back of the hand alone');
      end;
      Check(Changes > 100,'Palm color is visible only where the crease is present');
      if Age = haSenior then Check(MaxDelta > 0.25,'Custom palm color visible on seniors')
      else Check(MaxDelta < 0.07,'Custom adult palm color stays faint');
      PalmCreaseItem^ := DefaultPalmCreaseItem;
    end;
    AgeItem^.Value := Ord(haAdult);
    ExpectedSize := 1;
    ExpectedSkinCount := VariantSkinCount[haAdult,hsMale];
  end;

  procedure CheckPoseControls;
  var
    OpenSkin, FistSkin, MiddleSkin: TArray<TVertexColorNorm>;
    Pair: THandPosePair;
    OldData, NewData: string;
    SavedValue: PWideChar;

    procedure ExpectSkin(const Expected: TArray<TVertexColorNorm>; const Context: string);
    begin
      Check(CompareMem(SkinBuffer.Memory,@Expected[0],SkinBuffer.Size),Context);
    end;

  begin
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    PoseItem^.Value := Ord(hpOpen);
    Draw(False);
    OpenSkin := Snapshot(SkinBuffer);
    PoseItem^.Value := Ord(hpFist);
    Draw(False);
    FistSkin := Snapshot(SkinBuffer);
    PoseItem^.Value := Ord(hpOpen);
    AfterPoseItem^.Value := Ord(hpFist);
    Draw(False);
    ExpectSkin(OpenSkin,'Zero percent uses only the first selector');
    BlendItem^.Value := 100;
    Draw(False);
    ExpectSkin(FistSkin,'One hundred percent uses only the second selector');
    BlendItem^.Value := 50;
    Draw(False);
    MiddleSkin := Snapshot(SkinBuffer);
    Check(not CompareMem(@OpenSkin[0],@MiddleSkin[0],SkinBuffer.Size) and
      not CompareMem(@FistSkin[0],@MiddleSkin[0],SkinBuffer.Size),'Preset-only interpolation');

    // Older projects have only the hidden single preset or two edited poses and the old track.
    AfterPoseItem^.Value := Ord(hpOpen);
    BlendItem^.Value := 0;
    LegacyPoseItem^.Value := Ord(hpFist);
    Draw(False);
    ExpectSkin(FistSkin,'Existing projects keep their original single preset');
    Pair.BeforePose := PresetPose(hpOpen);
    Pair.AfterPose := PresetPose(hpFist);
    NewData := EncodeHandPoses(Pair);
    OldData := 'V1:'+Copy(NewData,4,Length(NewData));
    SavedValue := PoseDataItem^.Value;
    try
      PoseDataItem^.Value := PWideChar(OldData);
      LegacyBlendItem^.Value := 50;
      Draw(False);
      ExpectSkin(MiddleSkin,'Original edited pair and track');
      PoseDataItem^.Value := PWideChar(NewData);
      Draw(False);
      ExpectSkin(OpenSkin,'Migrated projects use their explicit basic selections');
    finally
      LegacyPoseItem^.Value := Ord(hpOpen);
      LegacyBlendItem^.Value := 0;
      PoseDataItem^.Value := SavedValue;
    end;
  end;

  procedure CheckEditedDraws;
  var
    Pair: THandPosePair;
    Encoded: string;
    Start, Middle, Finish: TArray<TVertexColorNorm>;
    SavedValue: PWideChar;
  begin
    CameraMode := 1;
    CameraModeActive := True;
    Obj.Flag := 4;
    MirrorItem^.Value := 0;
    PoseItem^.Value := 15;
    AfterPoseItem^.Value := 15;
    Pair.BeforePose := PresetPose(hpOpen);
    Pair.AfterPose := PresetPose(hpScissors);
    Pair.BeforePose.Angles[hdIndex,0] := ClampJointAngle(hpOpen,hdIndex,0,250,110);
    Pair.AfterPose.Angles[hdMiddle,1] := ClampJointAngle(hpScissors,hdMiddle,1,190,0);
    Encoded := EncodeHandPoses(Pair);
    SavedValue := PoseDataItem^.Value;
    PoseDataItem^.Value := PWideChar(Encoded);
    try
      BlendItem^.Value := 0;
      Draw(True);
      Start := Snapshot(SkinBuffer);
      BlendItem^.Value := 53;
      Draw(True);
      Middle := Snapshot(SkinBuffer);
      StyleItem^.Value := 2;
      Draw(False);
      StyleItem^.Value := 0;
      BlendItem^.Value := 100;
      Draw(True);
      Finish := Snapshot(SkinBuffer);
      Check(not CompareMem(@Start[0],@Middle[0],SkinBuffer.Size) and
        not CompareMem(@Middle[0],@Finish[0],SkinBuffer.Size),'All three edited frames differ');
      BlendItem^.Value := 53;
      MirrorItem^.Value := 1;
      Draw(False);
      CompareGeometry(Middle,Snapshot(SkinBuffer),True);
      MirrorItem^.Value := 0;
      BlendItem^.Value := 100;
      AfterPoseItem^.Value := Ord(hpOpen);
      Draw(False);
      Check(CompareMem(SkinBuffer.Memory,@RightSkin[0],SkinBuffer.Size),
        'A preset replaces only the selected edited endpoint');
      BlendItem^.Value := 0;
      Draw(True);
      Check(CompareMem(SkinBuffer.Memory,@Start[0],SkinBuffer.Size),
        'Changing the after selector leaves the before edit intact');
    finally
      MirrorItem^.Value := 0;
      BlendItem^.Value := 0;
      PoseItem^.Value := Ord(hpOpen);
      AfterPoseItem^.Value := Ord(hpOpen);
      PoseDataItem^.Value := SavedValue;
    end;
  end;

  procedure VerifyVersion(Version: Cardinal);
  const
    ChoiceNames: array[0..14] of string = ('基本','グー','チョキ','パー','0','1','2','3','4','5',
      '親指（グッド）','人差し指','中指','薬指','小指');
    AgeNames: array[THandAge] of string = ('乳児','幼児','小学生','中高生','成人','高齢者');
  var
    I, Changed: Integer;
    Age: THandAge;
    AgeList, SexList, StyleList: PSelectOption;
  begin
    Check(InitializePlugin(Version) = 1,'Initialize AUF2');
    try
      Table := GetFilterPluginTable();
      Check((Table <> nil) and (string(Table^.Name) = '手の演出') and
        (string(Table^.Label_) = 'SYNC') and
        (Table^.Flag = (FILTER_FLAG_VIDEO or FILTER_FLAG_INPUT or FILTER_FLAG_USERDATA)),
        'Media object registration');
      Items := PPointer(Table^.Items);
      BonesItem := Items^;
      Check((string(BonesItem^.Name) = 'ボーン表示') and (BonesItem^.Value = 0),
        'Bones hidden by default');
      Inc(Items);
      ColorItem := Items^;
      Check((string(ColorItem^.Name) = '肌') and (ColorItem^.R = $ED) and
        (ColorItem^.G = $B8) and (ColorItem^.B = $9F),'Default light skin color item');
      DefaultColorItem := ColorItem^;
      Inc(Items);
      NailItem := Items^;
      Check(string(NailItem^.Name) = '爪','Nail color item');
      DefaultNailItem := NailItem^;
      Inc(Items);
      NailGrowthItem := Items^;
      Check((string(NailGrowthItem^.Name) = '爪の長さ') and (NailGrowthItem^.Value = 0) and
        (NailGrowthItem^.S = 0) and (NailGrowthItem^.E = 100) and (NailGrowthItem^.Step = 1),
        'Nail length track starts at minimum and offers 101 settings');
      Inc(Items);
      GlossItem := Items^;
      Check((string(GlossItem^.Name) = '爪の光沢') and (GlossItem^.Value = 0),
        'Nail gloss has an automatic default');
      Inc(Items);
      CreaseItem := Items^;
      Check(string(CreaseItem^.Name) = 'シワ','Crease color item');
      DefaultCreaseItem := CreaseItem^;
      Inc(Items);
      PalmCreaseItem := Items^;
      Check(string(PalmCreaseItem^.Name) = '手のひらのシワ','Independent palm crease color item');
      DefaultPalmCreaseItem := PalmCreaseItem^;
      Inc(Items);
      MirrorItem := Items^;
      Check((string(MirrorItem^.Name) = '左右反転') and (MirrorItem^.Value = 0),'Right hand default');
      Inc(Items);
      ArmLengthItem := Items^;
      Check((string(ArmLengthItem^.Name) = '腕の長さ') and (ArmLengthItem^.Value = DefaultArmLength) and
        (ArmLengthItem^.S = 0) and (ArmLengthItem^.E = 100) and (ArmLengthItem^.Step = 1),
        'Arm length range and default');
      Inc(Items);
      SexItem := Items^;
      Check((string(SexItem^.Name) = '性別') and (SexItem^.Value = Ord(hsMale)),'Male default');
      SexList := PSelectOption(SexItem^.List);
      Check((string(SexList[0].Name) = '男性') and (SexList[0].Value = Ord(hsMale)) and
        (string(SexList[1].Name) = '女性') and (SexList[1].Value = Ord(hsFemale)) and
        (SexList[2].Name = nil),'Sex selector order');
      Inc(Items);
      AgeItem := Items^;
      Check((string(AgeItem^.Name) = '年齢') and (AgeItem^.Value = Ord(haAdult)),'Adult default');
      AgeList := PSelectOption(AgeItem^.List);
      for Age := Low(THandAge) to High(THandAge) do
        Check((string(AgeList[Ord(Age)].Name) = AgeNames[Age]) and
          (AgeList[Ord(Age)].Value = Ord(Age)),'Age selector order');
      Check(AgeList[Ord(High(THandAge))+1].Name = nil,'Exactly six ages');
      Inc(Items);
      StyleItem := Items^;
      Check((string(StyleItem^.Name) = '描画スタイル') and (StyleItem^.Value = 0),'Real drawing is the default');
      StyleList := PSelectOption(StyleItem^.List);
      Check((string(StyleList[0].Name) = 'リアル') and (StyleList[0].Value = 0) and
        (string(StyleList[1].Name) = 'イラスト') and (StyleList[1].Value = 1) and
        (string(StyleList[2].Name) = 'アニメ') and (StyleList[2].Value = 2) and
        (StyleList[3].Name = nil),'Drawing style selector order');
      Inc(Items);
      PoseItem := Items^;
      Check((string(PoseItem^.Name) = 'ポーズ前') and (PoseItem^.Value = Ord(hpOpen)),
        'First selector defaults to open pose');
      PoseList := PSelectOption(PoseItem^.List);
      for I := Low(ChoiceNames) to High(ChoiceNames) do
        Check((string(PoseList[I].Name) = ChoiceNames[I]) and (PoseList[I].Value = I),
          'Selector order and distinct selection IDs');
      Check((string(PoseList[15].Name) = '編集ポーズ') and (PoseList[15].Value = 15) and
        (PoseList[16].Name = nil),'Fifteen presets plus the edited choice');
      Inc(Items);
      AfterPoseItem := Items^;
      Check((string(AfterPoseItem^.Name) = 'ポーズ後') and (AfterPoseItem^.Value = Ord(hpOpen)) and
        (AfterPoseItem^.List = PoseItem^.List),'Second selector follows first with same presets');
      Inc(Items);
      BlendItem := Items^;
      Check((string(BlendItem^.Name) = 'ポーズ変化') and (BlendItem^.Value = 0) and
        (BlendItem^.S = 0) and (BlendItem^.E = 100) and (BlendItem^.Step = 1),
        'Blend track directly under the second selector with integer steps');
      Inc(Items);
      EditorButton := Items^;
      Check((string(EditorButton^.Name) = 'ポーズを編集') and Assigned(EditorButton^.Callback2),
        'Editor button registered');
      Inc(Items);
      PoseDataItem := Items^;
      Check((string(PoseDataItem^.Name) = '編集ポーズデータ') and (string(PoseDataItem^.Value) = ''),
        'New objects use preset until edited');
      Inc(Items);
      Check((string(PHideRule(Items^)^.Name) = '編集ポーズデータ') and
        (PHideRule(Items^)^.ConditionName = nil),'Pose data hidden');
      Inc(Items);
      LegacyPoseItem := Items^;
      Check(string(LegacyPoseItem^.Name) = 'ポーズ','Retain the old preset item for old projects');
      Inc(Items);
      Check((string(PHideRule(Items^)^.Name) = 'ポーズ') and
        (PHideRule(Items^)^.ConditionName = nil),'Hide legacy preset');
      Inc(Items);
      LegacyBlendItem := Items^;
      Check(string(LegacyBlendItem^.Name) = '変化','Retain the old track for old projects');
      Inc(Items);
      Check((string(PHideRule(Items^)^.Name) = '変化') and
        (PHideRule(Items^)^.ConditionName = nil),'Hide legacy track');
      Inc(Items);
      LegacyColorItem := Items^;
      Check(string(LegacyColorItem^.Name) = '手の色','Legacy color registered separately');
      DefaultLegacyItem := LegacyColorItem^;
      Inc(Items);
      Check((string(PHideRule(Items^)^.Name) = '手の色') and
        (PHideRule(Items^)^.ConditionName = nil),'Legacy color hidden');
      Inc(Items);
      Check(Items^ = nil,'Editor parameters and hidden values registered');
      Video.UserData := Table^.Func_Create(0);
      Check(Video.UserData <> nil,'Create instance');
      try
        CameraMode := 0;
        CameraModeActive := False;
        Obj.Flag := 0;
        Output.RY := 0;
        ViewAxis := Vec(0,0,1);
        Draw(True);
        Output.RY := 90;
        ViewAxis := Vec(-1,0,0);
        Draw(False);
        Output.RY := 180;
        ViewAxis := Vec(0,0,-1);
        Draw(True);
        Output.RY := 43;
        ViewAxis := Vec(-Sin(DegToRad(43)),0,Cos(DegToRad(43)));
        Draw(True);
        FailDraw := True;
        Draw(True);
        FailDraw := False;
        Output.Alpha := 0;
        Draw(True);
        Output.Alpha := 1;
        Obj.Flag := 4;
        CameraMode := 1;
        CameraModeActive := True;
        Draw(False);
        RightSkin := Snapshot(SkinBuffer);
        Check(RightSkin[0].R > RightSkin[0].G,'Default light skin color');
        SavePreview('right');

        ColorItem^.R := 255;
        ColorItem^.G := 255;
        ColorItem^.B := 255;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        CompareGeometry(RightSkin,OtherSkin,False);
        Check(OtherSkin[0].G > RightSkin[0].G+0.08,'White skin color');
        SavePreview('white');

        ColorItem^.R := 54;
        ColorItem^.G := 113;
        ColorItem^.B := 195;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        CompareGeometry(RightSkin,OtherSkin,False);
        Check(OtherSkin[0].B > OtherSkin[0].G+0.10,'Custom blue skin color');
        SavePreview('blue');

        ColorItem^ := DefaultColorItem;
        LegacyColorItem^.R := 54;
        LegacyColorItem^.G := 113;
        LegacyColorItem^.B := 195;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        Check(OtherSkin[0].B > OtherSkin[0].G+0.10,'Legacy stored hand color is read');
        ColorItem^.R := 230;
        ColorItem^.G := 53;
        ColorItem^.B := 48;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        Check(OtherSkin[0].R > OtherSkin[0].B+0.20,'New skin color takes precedence');
        LegacyColorItem^ := DefaultLegacyItem;
        ColorItem^ := DefaultColorItem;

        NailItem^.R := 10;
        NailItem^.G := 55;
        NailItem^.B := 252;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        CompareGeometry(RightSkin,OtherSkin,False);
        Changed := 0;
        for I := 0 to High(OtherSkin) do
          if OtherSkin[I].B > OtherSkin[I].R+0.22 then Inc(Changed);
        Check((Changed > 100) and (Changed < Length(OtherSkin) div 6),'Custom nail color is localized');
        NailItem^ := DefaultNailItem;

        CreaseItem^.R := 15;
        CreaseItem^.G := 244;
        CreaseItem^.B := 51;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        CompareGeometry(RightSkin,OtherSkin,False);
        Changed := 0;
        for I := 0 to High(OtherSkin) do
          if OtherSkin[I].G > OtherSkin[I].R+0.15 then Inc(Changed);
        Check((Changed > 100) and (Changed < Length(OtherSkin) div 6),'Custom crease color is localized');
        CreaseItem^ := DefaultCreaseItem;

        ColorItem^ := DefaultColorItem;
        Draw(True);
        CompareGeometry(RightSkin,Snapshot(SkinBuffer),False);
        RightBones := Snapshot(BonesBuffer);
        SavePreview('bones');

        MirrorItem^.Value := 1;
        Draw(True);
        CompareGeometry(RightSkin,Snapshot(SkinBuffer),True);
        CompareGeometry(RightBones,Snapshot(BonesBuffer),True);

        Draw(False);
        SavePreview('left');
        MirrorItem^.Value := 0;
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        CompareGeometry(RightSkin,OtherSkin,False);
        Check(CompareMem(@RightSkin[0],@OtherSkin[0],Length(RightSkin)*SizeOf(TVertexColorNorm)),
          'Restored right-hand color and geometry');
        CheckPresetDraws;
        CheckPoseControls;
        CheckEditedDraws;
        if Version >= 2011700 then
        begin
          CheckAppearanceDraws;
          CheckNailGrowthDraws;
          CheckPalmColor;
          CheckDrawingStyles;
          CheckNailGlossDraws;
          CheckArmLengthDraws;
        end;

        PoseItem^.Value := Ord(hpOpen);
        Draw(False);
        OtherSkin := Snapshot(SkinBuffer);
        Check(CompareMem(@RightSkin[0],@OtherSkin[0],Length(RightSkin)*SizeOf(TVertexColorNorm)),
          'Switching back restores the open hand');
        PoseItem^.Value := -1;
        Draw(False);
        CompareGeometry(RightSkin,Snapshot(SkinBuffer),False);
        PoseItem^.Value := Ord(hpOpen);
        Check(CameraQueries = Ord(Version >= 2011700),'Camera API version gate');

        PoseItem^.Value := Ord(hpFist);
        CameraMode := 0;
        CameraModeActive := False;
        Obj.Flag := 0;
        Output.RY := 63;
        ViewAxis := Vec(-Sin(DegToRad(63)),0,Cos(DegToRad(63)));
        Draw(True);
        PoseItem^.Value := Ord(hpScissors);
        Draw(True);
        Draw(False);
        PoseItem^.Value := Ord(hpOpen);
      finally
        Table^.Func_Destroy(0,Video.UserData);
      end;
    finally
      UninitializePlugin();
    end;
  end;

begin
  Dll := LoadLibrary(PChar(LibraryPath));
  Check(Dll <> 0,'Load production AUF2');
  try
    @RequiredVersion := GetProcAddress(Dll,'RequiredVersion');
    @InitializePlugin := GetProcAddress(Dll,'InitializePlugin');
    @UninitializePlugin := GetProcAddress(Dll,'UninitializePlugin');
    @GetFilterPluginTable := GetProcAddress(Dll,'GetFilterPluginTable');
    Check(Assigned(RequiredVersion) and Assigned(InitializePlugin) and
      Assigned(UninitializePlugin) and Assigned(GetFilterPluginTable),'DLL exports');
    Check((RequiredVersion() = 2011600) and (InitializePlugin(2011500) = 0),'Version gate');

    Output.SX := 1;
    Output.SY := 1;
    Output.SZ := 1;
    Output.Alpha := 1;
    Video.Object_ := @Obj;
    Video.SetImageData := SetImage;
    Video.SetDefaultAnchor := SetAnchor;
    Video.SetCullingState := SetCull;
    Video.GetOutputImageParam := GetOutput;
    Video.GetCameraMode := GetCamera;
    Video.DrawPoly := DrawPoly;
    VerifyVersion(2011600);
    VerifyVersion(2011700);
    Writeln('AUF2 callbacks: PASS');
  finally
    FreeLibrary(Dll);
  end;
end;

begin
  try
    CheckModels(ExpectedSkinCount,VariantSkinCount);
    ExpectedSize := 1;
    ExpectedArmLength := DefaultArmLength;
    SkinBuffer := TMemoryStream.Create;
    BonesBuffer := nil;
    try
      BonesBuffer := TMemoryStream.Create;
      IllustrationBuffer := TMemoryStream.Create;
      CheckPlugin(ParamStr(1));
    finally
      IllustrationBuffer.Free;
      BonesBuffer.Free;
      SkinBuffer.Free;
    end;
  except
    on E: Exception do
    begin
      Writeln('FAIL: ',E.Message);
      ExitCode := 1;
    end;
  end;
end.
