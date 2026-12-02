program Hand_RenderTests;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 手のメッシュと関節階層、および本番 AUF2 がホストへ送る頂点を検査する。

{$APPTYPE CONSOLE}
{$POINTERMATH ON}

uses
  System.SysUtils, System.Classes, System.Math, System.Generics.Collections, Winapi.Windows,
  AviUtl2FilterTypes in '..\Source\Lib\AviUtl2FilterTypes.pas',
  Hand_Mesh in '..\Source\Common\Hand_Mesh.pas',
  Hand_Details in '..\Source\Common\Hand_Details.pas',
  Hand_Model in '..\Source\Common\Hand_Model.pas';

type
  TRequiredVersion = function: Cardinal; cdecl;
  TInitializePlugin = function(Version: Cardinal): Byte; cdecl;
  TUninitializePlugin = procedure; cdecl;
  TGetFilterPluginTable = function: PFILTER_PLUGIN_TABLE; cdecl;
  PDrawVertex = ^TVertexColorNorm;

var
  SkinBuffer, BonesBuffer: TMemoryStream;
  Obj: TOBJECT_INFO;
  Output: TOBJECT_IMAGE_PARAM;
  Video: TFILTER_PROC_VIDEO;
  CameraMode, CameraQueries, SkinCount, BoneCount, DrawCalls: Integer;
  ExpectedSkinCount: Integer;
  PreviousDepth: Single;
  ViewAxis: TVec3;
  HasImage, HasAnchor, Cull, CameraModeActive, ExpectBones, FailDraw: Boolean;

procedure Check(Condition: Boolean; const MessageText: string);
begin
  if not Condition then raise Exception.Create(MessageText);
end;

function InsideMesh(const Mesh: THandMesh; const P: TVec3): Boolean;
var
  Tri: THandTriangle;
  A, B, C, AB, AC: TVec3;
  X, Y, D, U, V, Z: Double;
begin
  Result := False;
  X := P.X+0.00031;
  Y := P.Y+0.00071;
  for Tri in Mesh.Triangles do
  begin
    A := Mesh.Vertices[Tri[0]].Position;
    B := Mesh.Vertices[Tri[1]].Position;
    C := Mesh.Vertices[Tri[2]].Position;
    AB := Subtract(B,A);
    AC := Subtract(C,A);
    D := AB.X*AC.Y-AB.Y*AC.X;
    if Abs(D) < 1E-10 then Continue;
    U := ((X-A.X)*AC.Y-(Y-A.Y)*AC.X)/D;
    V := (AB.X*(Y-A.Y)-AB.Y*(X-A.X))/D;
    if (U < 0) or (V < 0) or (U+V > 1) then Continue;
    Z := A.Z+U*AB.Z+V*AC.Z;
    if Z > P.Z then Result := not Result;
  end;
end;

procedure CheckThumbSilhouette(const Skin: THandMesh);
const
  WebX = -17.5; // 人差し指と中指の間を、手の甲側から見た断面。
var
  ThumbTipY, WebY, T: Single;
  Vertex: THandVertex;
  Face: THandTriangle;
  A, B: TVec3;
  I: Integer;
begin
  ThumbTipY := MaxSingle;
  for Vertex in Skin.Vertices do
    if Vertex.Position.X < -60 then
      ThumbTipY := Min(ThumbTipY,Vertex.Position.Y);
  WebY := MaxSingle;
  for Face in Skin.Triangles do
    for I := 0 to 2 do
    begin
      A := Skin.Vertices[Face[I]].Position;
      B := Skin.Vertices[Face[(I+1) mod 3]].Position;
      if (A.X < WebX) = (B.X < WebX) then Continue;
      T := (WebX-A.X)/(B.X-A.X);
      WebY := Min(WebY,A.Y+T*(B.Y-A.Y));
    end;
  Check(InRange(WebY-ThumbTipY,2.0,8.0),
    Format('Thumb tip slightly past web (%.2f units)',[WebY-ThumbTipY]));
  Writeln(Format('Thumb tip reach past index-middle web: %.2f units',[WebY-ThumbTipY]));
end;
procedure CheckModel;
var
  Hand, Mirrored: THandModel;
  EdgeUse: TDictionary<UInt64,Integer>;
  Tri: THandTriangle;
  Joint: THandJoint;
  NailCounts, TipCounts, KnuckleCounts, IPCounts: array[THandDigit] of Integer;
  I, J, A, B, Total, FacesAgainstNormal: Integer;
  Key: UInt64;
  Sign: Integer;
  Edge, Edge2, N: TVec3;
  MinY, MaxY: Single;
  Parents: TArray<Integer>;
  Digit: THandDigit;
  Detail: THandDetail;
  Vertex: THandVertex;
  VisibleNail, VisiblePalmCrease, VisibleBackCrease: Boolean;

  function Root(Index: Integer): Integer;
  begin
    Result := Index;
    while Parents[Result] <> Result do Result := Parents[Result];
  end;

begin
  Hand := BuildHandModel;
  Check(Length(Hand.Skin.Triangles) > 5000,'Detailed hand surface');
  CheckThumbSilhouette(Hand.Skin);
  ExpectedSkinCount := Length(Hand.Skin.Triangles)*3;
  MinY := 0;
  MaxY := 0;
  for I := 0 to High(Hand.Skin.Vertices) do
  begin
    MinY := Min(MinY,Hand.Skin.Vertices[I].Position.Y);
    MaxY := Max(MaxY,Hand.Skin.Vertices[I].Position.Y);
  end;
  Check(InRange(MinY,-151,-147) and InRange(MaxY,295,299) and
    (MaxY < HandAnchorHeight/2),'Extended forearm and unchanged fingertip extent');
  Check(InsideMesh(Hand.Skin,Vec(-42,15,0)) and InsideMesh(Hand.Skin,Vec(63,22,0)),
    'Palm reaches both sides of the knuckles');
  Check(InsideMesh(Hand.Skin,Vec(-33,245,1)) and
    InsideMesh(Hand.Skin,Vec(3,245,20)),'Forearm has width and depth');
  Check((Length(Hand.Joints) = 26) and (Hand.Joints[0].Kind = hjForearmEnd) and
    (Hand.Joints[1].Kind = hjWrist) and (Hand.Joints[1].Parent = 0),'Forearm to wrist hierarchy');
  SetLength(Parents,Length(Hand.Skin.Vertices));
  for I := 0 to High(Parents) do Parents[I] := I;
  EdgeUse := TDictionary<UInt64,Integer>.Create;
  try
    FacesAgainstNormal := 0;
    for Tri in Hand.Skin.Triangles do
    begin
      Edge := Subtract(Hand.Skin.Vertices[Tri[1]].Position,Hand.Skin.Vertices[Tri[0]].Position);
      Edge2 := Subtract(Hand.Skin.Vertices[Tri[2]].Position,Hand.Skin.Vertices[Tri[0]].Position);
      N := Cross(Edge,Edge2);
      Check(Dot(N,N) > 1E-12,'Nondegenerate skin face');
      if Dot(N,Hand.Skin.Vertices[Tri[0]].Normal) <= 0 then Inc(FacesAgainstNormal);
      for J := 0 to 2 do
      begin
        A := Tri[J];
        B := Tri[(J+1) mod 3];
        Parents[Root(A)] := Root(B);
        Sign := 1;
        if A > B then Sign := -1;
        Key := (UInt64(Min(A,B)) shl 32) or UInt64(Max(A,B));
        if not EdgeUse.TryGetValue(Key,Total) then Total := 0;
        EdgeUse.AddOrSetValue(Key,Total+10+Sign);
      end;
    end;
    Check(FacesAgainstNormal*100 < Length(Hand.Skin.Triangles),'Outward normals');
    for Total in EdgeUse.Values do Check(Total = 20,'Sealed, consistently wound skin');
    for I := 1 to High(Parents) do Check(Root(I) = Root(0),'One connected surface');
    Check(Length(Parents)-EdgeUse.Count+Length(Hand.Skin.Triangles) = 2,'No surface tunnels');
  finally
    EdgeUse.Free;
  end;

  FillChar(NailCounts,SizeOf(NailCounts),0);
  for Detail in Hand.Details do
  begin
    Check(InRange(Detail.Joint,0,High(Hand.Joints)),'Surface detail has a bind joint');
    if Detail.Kind <> dkNail then Continue;
    Joint := Hand.Joints[Detail.Joint];
    Check((Joint.Kind = hjInterphalangeal) and
      (Hand.Joints[Detail.Joint+1].Kind = hjTip),'Nail binds to distal phalanx');
    Inc(NailCounts[Joint.Digit]);
  end;
  for Digit := Low(THandDigit) to High(THandDigit) do
    Check(NailCounts[Digit] = 1,'Each digit has one nail');
  VisibleNail := False;
  VisiblePalmCrease := False;
  VisibleBackCrease := False;
  for Vertex in Hand.Skin.Vertices do
  begin
    if Vertex.Nail > 0.9 then VisibleNail := True;
    if (Vertex.Crease > 0.5) and (Vertex.Normal.Z > 0.5) then VisiblePalmCrease := True;
    if (Vertex.Crease > 0.25) and (Vertex.Normal.Z < -0.5) then VisibleBackCrease := True;
    Check((Vertex.Nail <= 0) or (Vertex.Normal.Z < -0.17),'Nails stay on the back of the fingers');
  end;
  Check(VisibleNail and VisiblePalmCrease and VisibleBackCrease,'Visible nail and crease detail');

  Mirrored := BuildHandModel(True);
  Check((Length(Mirrored.Skin.Vertices) = Length(Hand.Skin.Vertices)) and
    (Mirrored.Skin.Vertices[0].Position.X = -Hand.Skin.Vertices[0].Position.X) and
    (Mirrored.Skin.Triangles[0][1] = Hand.Skin.Triangles[0][2]),'Mirror coordinates and winding');
  FillChar(TipCounts,SizeOf(TipCounts),0);
  FillChar(KnuckleCounts,SizeOf(KnuckleCounts),0);
  FillChar(IPCounts,SizeOf(IPCounts),0);
  for I := 0 to High(Hand.Joints) do
  begin
    Joint := Hand.Joints[I];
    Check((Joint.Parent < I) and (Joint.Parent >= -1) and
      ((Joint.Parent = -1) = (I = 0)),'Rooted joint hierarchy');
    Check(Mirrored.Joints[I].Position.X = -Joint.Position.X,'Mirror joint');
    Check(InsideMesh(Hand.Skin,Joint.Position),'Joint inside skin '+IntToStr(I));
    if Joint.Parent >= 0 then
      for J := 1 to 3 do
        Check(InsideMesh(Hand.Skin,Add(Scale(Joint.Position,J/4),
          Scale(Hand.Joints[Joint.Parent].Position,1-J/4))),'Bone inside skin '+IntToStr(I));
    case Joint.Kind of
      hjTip: Inc(TipCounts[Joint.Digit]);
      hjKnuckle: Inc(KnuckleCounts[Joint.Digit]);
      hjInterphalangeal: Inc(IPCounts[Joint.Digit]);
    end;
  end;
  for Digit := Low(THandDigit) to High(THandDigit) do
  begin
    Check((TipCounts[Digit] = 1) and (KnuckleCounts[Digit] = 1),'Finger tip and MCP');
    if Digit = hdThumb then Check(IPCounts[Digit] = 1,'Thumb IP')
    else Check(IPCounts[Digit] = 2,'Finger PIP and DIP');
  end;
  Writeln(Format('Mesh: %d vertices, %d triangles, %d joints',
    [Length(Parents),Length(Hand.Skin.Triangles),Length(Hand.Joints)]));
end;

procedure SetImage(Pixel: PPIXEL_RGBA; Width, Height: Integer); cdecl;
begin
  HasImage := (Pixel <> nil) and (Width = 1) and (Height = 1) and (Pixel^.A = 255);
end;

procedure SetAnchor(Width, Height: Integer); cdecl;
begin
  HasAnchor := (Width = HandAnchorWidth) and (Height = HandAnchorHeight);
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
  Center: TVec3;
  Depth: Single;
  I: Integer;
begin
  Inc(DrawCalls);
  Check(HasImage and HasAnchor and Cull,'Draw state');
  Check((Format = 2) and (Resource = nil) and (Vertices <> nil) and
    (Count > 0) and (Count mod 3 = 0) and (Count <= 12288),'Polygon ABI');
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

procedure SavePreview(const Name: string);
var
  Folder: string;
begin
  Folder := ParamStr(2);
  if Folder = '' then Exit;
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
  ColorItem: PFILTER_ITEM_COLOR;
  DefaultColorItem: TFILTER_ITEM_COLOR;
  Items: PPointer;
  RightSkin, RightBones, OtherSkin: TArray<TVertexColorNorm>;

  procedure Draw(ShowBones: Boolean);
  begin
    SkinBuffer.Size := 0;
    BonesBuffer.Size := 0;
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
    else Check((SkinCount = ExpectedSkinCount) and ((BoneCount > 0) = ShowBones),'Model and bone passes');
  end;

  procedure VerifyVersion(Version: Cardinal);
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
      Check((string(ColorItem^.Name) = '手の色') and (ColorItem^.R = $ED) and
        (ColorItem^.G = $B8) and (ColorItem^.B = $9F),'Default light skin color item');
      DefaultColorItem := ColorItem^;
      Inc(Items);
      MirrorItem := Items^;
      Check((string(MirrorItem^.Name) = '左右反転') and (MirrorItem^.Value = 0),'Right hand default');
      Inc(Items);
      Check(Items^ = nil,'Three visible controls');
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
        Check(CameraQueries = Ord(Version >= 2011700),'Camera API version gate');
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
    CheckModel;
    SkinBuffer := TMemoryStream.Create;
    BonesBuffer := nil;
    try
      BonesBuffer := TMemoryStream.Create;
      CheckPlugin(ParamStr(1));
    finally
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
