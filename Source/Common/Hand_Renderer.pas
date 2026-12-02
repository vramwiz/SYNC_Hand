unit Hand_Renderer;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 手と検証用の関節メッシュを、標準描画の座標系で AviUtl2 の DrawPoly に送る。

interface

uses
  AviUtl2FilterTypes, Hand_Mesh, Hand_Model, Hand_Pose;

type
  THandDrawStyle = (hdsReal, hdsIllustration, hdsAnime);

  THandDepthItem = record
    Triangle: Integer;
    Depth: Single;
    Outline: Boolean;
  end;

  THandColors = record
    Skin, Nail, Crease, PalmCrease: Cardinal; // $RRGGBB
  end;

  THandDrawOptions = record
    ShowBones, Mirrored: Boolean;
    Pose: THandPose;
    Age: THandAge;
    Sex: THandSex;
    Style: THandDrawStyle;
    Colors: THandColors;
    HasEdit: Boolean;
    EditPoses: THandPosePair;
    PoseMix, NailGrowth, NailGloss, ArmLength: Single;
  end;

  THandPalette = record
    Skin, Nail, NailTip, Crease, PalmCrease: TVec3;
    DefaultCrease: Boolean;
    CreaseStrength, NailGloss: Single;
  end;

  PRenderHand = ^TRenderHand;
  TRenderHand = record
    Skin: THandMesh;
    Centroids: TArray<TVec3>;
    Bones: TArray<TVertexColorNorm>;
  end;

  // 各エフェクトの色・視線に対応する送出頂点を保持する。
  THandRenderer = class
  private
    FShadedSkin, FStream: TArray<TVertexColorNorm>;
    FOutlineVertices, FIllustrationStream: TArray<TVertexColor>;
    FDepthItems: TArray<THandDepthItem>;
    FAxis: TVec3;
    FColors: THandColors;
    FAge: THandAge;
    FSex: THandSex;
    FStyle: THandDrawStyle;
    FVariant: TRenderHand;
    FHasEdit: Boolean;
    FEditPoses: THandPosePair;
    FPoseMix, FNailGrowth, FNailGloss, FArmLength: Single;
    FAlpha: Single;
    FPose: THandPose;
    FMirrored, FSorted, FValid: Boolean;
    function GeometryChanged(const Options: THandDrawOptions): Boolean;
    function ViewFor(const Options: THandDrawOptions; const Shape: THandProportions): PRenderHand;
    procedure UpdateSkin(const Options: THandDrawOptions; const Shape: THandProportions;
      const Render: TRenderHand; const Axis: TVec3; SortDepth: Boolean; Alpha: Single);
  public
    // Video は呼び出し中だけ借用する。ホストの変換でポリゴンを描画する。
    procedure Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions;
      CameraAPIAvailable: Boolean);
  end;

const
  DefaultHandColor = $EDB89F;
  DefaultNailColor = $F1C4B1;
  DefaultCreaseColor = $B98F7C;
  DefaultPalmCreaseColor = $B28A7D;
  HandOutlineWidth = 1.42;

// DLL が所有する読み取り専用の描画用頂点を生成し、終了時に解放する。
procedure PrepareHandRenderer;
procedure ReleaseHandRenderer;
// 年齢・性別の基準メッシュを共有する。返り値の配列は読み取り用。
function VariantModel(Age: THandAge; Sex: THandSex;
  const Shape: THandProportions): THandModel;
// 既定色の補正とユーザーの配色をまとめ、両方の描画先へ渡す。
function HandPalette(const Colors: THandColors; const Shape: THandProportions;
  NailGloss: Single = 0): THandPalette;
// 照明や爪の反射を頂点色へ反映する。頂点の座標や法線はそのまま使う。
function ShadeHandVertex(const V: THandVertex; const Palette: THandPalette;
  Style: THandDrawStyle = hdsReal): TVec3;

implementation

uses
  System.Math, System.SysUtils, System.SyncObjs, System.Generics.Collections, System.Generics.Defaults;

const
  WhitePixel: TPIXEL_RGBA = (R:255; G:255; B:255; A:255);
  KeyLight: TVec3 = (X:-0.36; Y:-0.49; Z:-0.794);
  FillLight: TVec3 = (X:0.52; Y:-0.36; Z:0.774);
  RedBone: TVec3 = (X:0.81; Y:0.045; Z:0.075);
  RedJoint: TVec3 = (X:0.97; Y:0.075; Z:0.11);
  LightTip: TVec3 = (X:1; Y:0.23; Z:0.27);
  CameraSkinAlpha = 0.62;
  ObjectFlagCameraTarget = 4;
  MaxDrawVertices = 12288;

type
  THandViews = array[THandPose,Boolean] of TRenderHand;

var
  Hands: THandViews;
  Models: array[THandAge,THandSex] of THandModel;
  ModelLock: TCriticalSection;
  DepthComparer: IComparer<THandDepthItem>;

function CompareDepth(const A, B: THandDepthItem): Integer;
begin
  if A.Depth > B.Depth then Exit(-1);
  if A.Depth < B.Depth then Exit(1);
  if A.Outline <> B.Outline then Exit(Ord(B.Outline)-Ord(A.Outline));
  Result := A.Triangle-B.Triangle;
end;

function MakeVertex(const Position, Normal, Color: TVec3; Alpha: Single): TVertexColorNorm;
begin
  Result.X := Position.X;
  Result.Y := Position.Y;
  Result.Z := Position.Z;
  Result.NX := Normal.X;
  Result.NY := Normal.Y;
  Result.NZ := Normal.Z;
  Result.R := Color.X*Alpha;
  Result.G := Color.Y*Alpha;
  Result.B := Color.Z*Alpha;
  Result.A := Alpha;
end;

function RGB(Color: Cardinal): TVec3;
begin
  Result := Vec(((Color shr 16) and $FF)/255,((Color shr 8) and $FF)/255,(Color and $FF)/255);
end;

function HandPalette(const Colors: THandColors; const Shape: THandProportions;
  NailGloss: Single): THandPalette;
begin
  Result.Skin := RGB(Colors.Skin);
  if (Colors.Skin = DefaultHandColor) and (Shape.SkinLight > 0) then
    Result.Skin := Add(Scale(Result.Skin,1-Shape.SkinLight),
      Scale(Vec(1,0.975,0.947),Shape.SkinLight));
  if Colors.Nail = DefaultNailColor then
  begin
    Result.Nail := Add(Scale(Result.Skin,0.73),Vec(0.267,0.244,0.239));
    Result.NailTip := Vec(0.994,0.960,0.932);
  end
  else
  begin
    Result.Nail := RGB(Colors.Nail);
    Result.NailTip := Add(Scale(Result.Nail,0.87),Vec(0.13,0.13,0.13));
  end;
  Result.Crease := RGB(Colors.Crease);
  Result.PalmCrease := RGB(Colors.PalmCrease);
  if Colors.PalmCrease = DefaultPalmCreaseColor then
    Result.PalmCrease := Scale(Vec(Result.Skin.X,0.95*Result.Skin.Y,0.98*Result.Skin.Z),0.77);
  Result.DefaultCrease := Colors.Crease = DefaultCreaseColor;
  Result.CreaseStrength := Shape.CreaseStrength;
  Result.NailGloss := NailGloss;
end;

function ToneStep(Low, High, Light: Single): Single; inline;
var
  T: Single;
begin
  T := EnsureRange((Light-Low)/(High-Low),0.0,1.0);
  Result := T*T*(3-2*T);
end;

function ShadeHandVertex(const V: THandVertex; const Palette: THandPalette;
  Style: THandDrawStyle): TVec3;
var
  Light, Palm, Crease, TipLight, Glint: Single;
  Base: TVec3;
begin
  Base := Palette.Skin;
  Palm := V.PalmTone;
  if Style = hdsAnime then Palm := 0;
  Result := Vec(Base.X+0.07*Palm*(1-Base.X),Base.Y+0.065*Palm*(1-Base.Y),
    Base.Z+0.071*Palm*(1-Base.Z));
  if V.Nail > 0 then
  begin
    Result := Add(Scale(Result,1-V.Nail),Scale(Palette.Nail,V.Nail));
    if Style = hdsAnime then
    begin
      TipLight := 0.13*V.NailTip;
      Result := Add(Scale(Result,1-TipLight),Scale(Palette.NailTip,TipLight));
    end
    else
      Result := Add(Scale(Result,1-0.23*V.NailTip),Scale(Palette.NailTip,0.23*V.NailTip));
  end;

  if Style = hdsAnime then
    Light := 1
  else
  begin
    Light := 0.68+0.32*Max(0,Dot(V.Normal,KeyLight))+
      0.25*Max(0,Dot(V.Normal,FillLight));
    Light := Min(1.0,Light);
    // 影・中間色・明部を使い、境界だけ狭い幅でなじませる。
    if Style = hdsIllustration then
      Light := 0.73+0.14*ToneStep(0.765,0.805,Light)+0.13*ToneStep(0.885,0.929,Light);
  end;
  Crease := V.Crease*Palette.CreaseStrength;
  if Palette.DefaultCrease then
  begin
    case Style of
      hdsIllustration: Light := Light*(1-0.17*Crease);
      hdsAnime: Light := Light*(1-0.13*Crease);
    else
      Light := Light*(1-0.22*Crease);
    end;
  end
  else
  begin
    Crease := Min(1.0,Crease);
    Result := Add(Scale(Result,1-Crease),Scale(Palette.Crease,Crease));
  end;
  if V.PalmCrease > 0 then
    Result := Add(Scale(Result,1-V.PalmCrease),Scale(Palette.PalmCrease,V.PalmCrease));
  Result := Scale(Result,Light);
  if (Palette.NailGloss > 0) and (V.NailGlint > 0) then
  begin
    case Style of
      hdsAnime: Glint := 0.82*ToneStep(0.38,0.60,V.NailGlint);
      hdsIllustration: Glint := ToneStep(0.13,0.84,V.NailGlint);
    else
      Glint := V.NailGlint*(0.57+0.43*Max(0,Dot(V.Normal,KeyLight)));
    end;
    Glint := Glint*Palette.NailGloss;
    Result := Add(Scale(Result,1-Glint),Scale(Vec(1,0.99,0.98),Glint));
  end;
end;

procedure PrepareSkin(var Render: TRenderHand; const Skin: THandMesh);
var
  I: Integer;
  Tri: THandTriangle;
  Center: TVec3;
begin
  Render.Skin := Skin;
  SetLength(Render.Centroids,Length(Skin.Triangles));
  for I := 0 to High(Skin.Triangles) do
  begin
    Tri := Skin.Triangles[I];
    Center := Add(Skin.Vertices[Tri[0]].Position,
      Add(Skin.Vertices[Tri[1]].Position,Skin.Vertices[Tri[2]].Position));
    Render.Centroids[I] := Scale(Center,1/3);
  end;
end;

function PrepareBones(const Joints: TArray<THandJoint>; RadiusScale: Single = 1): TArray<TVertexColorNorm>;
const
  Segments = 10;
  Bands = 6;
var
  Vertices: TList<TVertexColorNorm>;
  I, Parent: Integer;
  Joint: THandJoint;

  procedure AddTriangle(const A, B, C: TVertexColorNorm);
  begin
    Vertices.Add(A);
    Vertices.Add(C);
    Vertices.Add(B);
  end;

  function TubeVertex(const Center, U, V: TVec3; Angle, Radius: Single): TVertexColorNorm;
  var
    N: TVec3;
  begin
    N := Add(Scale(U,Cos(Angle)),Scale(V,Sin(Angle)));
    Result := MakeVertex(Add(Center,Scale(N,Radius)),N,RedBone,1);
  end;

  procedure AddTube(const A, B: TVec3);
  var
    Axis, U, V: TVec3;
    J: Integer;
    Angle1, Angle2: Single;
    V0, V1, V2, V3: TVertexColorNorm;
  begin
    Axis := Normalize(Subtract(B,A));
    U := Normalize(Cross(Axis,Vec(0,0,1)));
    V := Cross(Axis,U);
    for J := 0 to Segments-1 do
    begin
      Angle1 := 2*Pi*J/Segments;
      Angle2 := 2*Pi*(J+1)/Segments;
      V0 := TubeVertex(A,U,V,Angle1,1.35*RadiusScale);
      V1 := TubeVertex(A,U,V,Angle2,1.35*RadiusScale);
      V2 := TubeVertex(B,U,V,Angle2,1.35*RadiusScale);
      V3 := TubeVertex(B,U,V,Angle1,1.35*RadiusScale);
      AddTriangle(V0,V1,V2);
      AddTriangle(V0,V2,V3);
    end;
  end;

  function JointVertex(const Center, Color: TVec3; Band, Segment: Integer;
    Radius: Single): TVertexColorNorm;
  var
    Latitude, Longitude: Single;
    N: TVec3;
  begin
    Latitude := Pi*Band/Bands;
    Longitude := 2*Pi*Segment/Segments;
    N := Vec(Sin(Latitude)*Cos(Longitude),Sin(Latitude)*Sin(Longitude),Cos(Latitude));
    Result := MakeVertex(Add(Center,Scale(N,Radius)),N,Color,1);
  end;

  procedure AddJoint(const J: THandJoint);
  var
    Band, Segment: Integer;
    Radius: Single;
    Color: TVec3;
    V0, V1, V2, V3: TVertexColorNorm;
  begin
    Color := RedJoint;
    case J.Kind of
      hjWrist: Radius := 4.7;
      hjMetacarpalBase: Radius := 2.6;
      hjKnuckle: Radius := 3.8;
      hjForearmEnd, hjTip:
        begin
          Radius := 2.15;
          Color := LightTip;
        end;
    else
      Radius := 3.15;
    end;
    Radius := Radius*RadiusScale;
    for Band := 0 to Bands-1 do
      for Segment := 0 to Segments-1 do
      begin
        V0 := JointVertex(J.Position,Color,Band,Segment,Radius);
        V1 := JointVertex(J.Position,Color,Band+1,Segment,Radius);
        V2 := JointVertex(J.Position,Color,Band+1,Segment+1,Radius);
        V3 := JointVertex(J.Position,Color,Band,Segment+1,Radius);
        if Band < Bands-1 then AddTriangle(V0,V1,V2);
        if Band > 0 then AddTriangle(V0,V2,V3);
      end;
  end;

begin
  Vertices := TList<TVertexColorNorm>.Create;
  try
    for I := 0 to High(Joints) do
    begin
      Parent := Joints[I].Parent;
      if Parent >= 0 then AddTube(Joints[Parent].Position,Joints[I].Position);
    end;
    for Joint in Joints do AddJoint(Joint);
    Result := Vertices.ToArray;
  finally
    Vertices.Free;
  end;
end;

function MirrorBones(const Bones: TArray<TVertexColorNorm>): TArray<TVertexColorNorm>;
var
  I: Integer;
  V: TVertexColorNorm;
begin
  Result := Copy(Bones);
  for I := 0 to High(Result) do
  begin
    Result[I].X := -Result[I].X;
    Result[I].NX := -Result[I].NX;
  end;
  for I := 0 to Length(Result) div 3-1 do
  begin
    V := Result[I*3+1];
    Result[I*3+1] := Result[I*3+2];
    Result[I*3+2] := V;
  end;
end;
procedure PreparePoseViews(Pose: THandPose; const Skin: THandMesh; const Joints: TArray<THandJoint>);
var
  Reflected: THandMesh;
begin
  PrepareSkin(Hands[Pose,False],Skin);
  Hands[Pose,False].Bones := PrepareBones(Joints);
  Reflected.Vertices := Copy(Skin.Vertices);
  Reflected.Triangles := Copy(Skin.Triangles);
  Reflected.MirrorX;
  PrepareSkin(Hands[Pose,True],Reflected);
  Hands[Pose,True].Bones := MirrorBones(Hands[Pose,False].Bones);
end;

procedure PrepareHandRenderer;
var
  Hand: THandModel;
  Pose: THandPose;
  Posed: TPosedHand;
begin
  if Assigned(DepthComparer) then Exit;
  ModelLock := TCriticalSection.Create;
  Hand := BuildHandModel;
  Models[haAdult,hsMale] := Hand;
  PreparePoseViews(hpOpen,Hand.Skin,Hand.Joints);
  for Pose := Succ(Low(THandPose)) to High(THandPose) do
  begin
    Posed := BuildHandPose(Hand,Pose);
    PreparePoseViews(Pose,Posed.Skin,Posed.Joints);
  end;
  DepthComparer := TComparer<THandDepthItem>.Construct(CompareDepth);
end;

procedure ReleaseHandRenderer;
var
  Age: THandAge;
  Sex: THandSex;
begin
  Hands := Default(THandViews);
  for Age := Low(THandAge) to High(THandAge) do
    for Sex := Low(THandSex) to High(THandSex) do
      Models[Age,Sex] := Default(THandModel);
  FreeAndNil(ModelLock);
  DepthComparer := nil;
end;

function VariantModel(Age: THandAge; Sex: THandSex;
  const Shape: THandProportions): THandModel;
begin
  ModelLock.Acquire;
  try
    if Length(Models[Age,Sex].Joints) = 0 then
      Models[Age,Sex] := BuildHandModel(Shape);
    Result := Models[Age,Sex];
  finally
    ModelLock.Release;
  end;
end;

function THandRenderer.GeometryChanged(const Options: THandDrawOptions): Boolean;
begin
  Result := not FValid or (FAge <> Options.Age) or (FSex <> Options.Sex) or
    (FPose <> Options.Pose) or (FMirrored <> Options.Mirrored) or (FNailGrowth <> Options.NailGrowth) or
    (FArmLength <> Options.ArmLength) or (FHasEdit <> Options.HasEdit) or (Options.HasEdit and
      ((FPoseMix <> Options.PoseMix) or
        not CompareMem(@FEditPoses,@Options.EditPoses,SizeOf(FEditPoses))));
end;

function THandRenderer.ViewFor(const Options: THandDrawOptions;
  const Shape: THandProportions): PRenderHand;
var
  Hand: THandModel;
  Posed: TPosedHand;
  I: Integer;
  View: TRenderHand;
begin
  if not Options.HasEdit and (Options.NailGrowth = 0) and
    (Options.ArmLength = DefaultArmLength) and (Options.Age = haAdult) and
    (Options.Sex = hsMale) then
    Exit(@Hands[Options.Pose,Options.Mirrored]);
  if GeometryChanged(Options) then
  begin
    Hand := VariantModel(Options.Age,Options.Sex,Shape);
    if Options.NailGrowth > 0 then Hand.SetNailGrowth(Options.NailGrowth);
    Hand.SetArmLength(Options.ArmLength);
    if Options.HasEdit then
      Posed := BuildEditedHand(Hand,Options.EditPoses,Options.PoseMix)
    else
      Posed := BuildHandPose(Hand,Options.Pose);
    // 基本ポーズの配列は共有モデルを指すため、サイズや反転を適用する前に複製する。
    if not Options.HasEdit and (Options.Pose = hpOpen) and
      (Options.ArmLength = DefaultArmLength) then
    begin
      if Options.NailGrowth = 0 then Posed.Skin.Vertices := Copy(Posed.Skin.Vertices);
      Posed.Joints := Copy(Posed.Joints);
    end;
    if Shape.Size <> 1 then
    begin
      for I := 0 to High(Posed.Skin.Vertices) do
        Posed.Skin.Vertices[I].Position := Scale(Posed.Skin.Vertices[I].Position,Shape.Size);
      for I := 0 to High(Posed.Joints) do
        Posed.Joints[I].Position := Scale(Posed.Joints[I].Position,Shape.Size);
    end;
    if Options.Mirrored then
    begin
      Posed.Skin.Triangles := Copy(Posed.Skin.Triangles);
      Posed.Skin.MirrorX;
    end;
    PrepareSkin(View,Posed.Skin);
    View.Bones := PrepareBones(Posed.Joints,Shape.Size*Shape.FingerWidth);
    if Options.Mirrored then View.Bones := MirrorBones(View.Bones);
    FValid := False;
    FVariant := View;
  end;
  Result := @FVariant;
end;

function DepthAxis(const Output: TOBJECT_IMAGE_PARAM): TVec3;
var
  SX, CX, SY, CY: Double;
begin
  SinCos(DegToRad(Output.RX),SX,CX);
  SinCos(DegToRad(Output.RY),SY,CY);
  Result := Normalize(Vec(-SY*Output.SX,SX*CY*Output.SY,CX*CY*Output.SZ));
end;

procedure THandRenderer.UpdateSkin(const Options: THandDrawOptions; const Shape: THandProportions;
  const Render: TRenderHand; const Axis: TVec3; SortDepth: Boolean; Alpha: Single);
var
  I, Index, FaceCount, DrawFaceCount, Offset: Integer;
  Palette: THandPalette;
  Tri: THandTriangle;
  V: THandVertex;
  P: TVec3;
  OutlineAlpha: Single;
  ReTint, ReOrder, Changed, StyleChanged, HasOutline, OutlineFace: Boolean;

  function OutlineDepth(Index: Integer): Single;
  var
    Point: TVertexColor;
  begin
    Point := FOutlineVertices[Index];
    Result := Point.X*Axis.X+Point.Y*Axis.Y+Point.Z*Axis.Z;
  end;

  procedure WriteIllustrationFace(const Face: THandTriangle; Start: Integer; Outline: Boolean);
  begin
    if Outline then
    begin
      // 反転した面の裏側だけを残し、皮膚で隠れる内側を奥行きで処理する。
      FIllustrationStream[Start] := FOutlineVertices[Face[0]];
      FIllustrationStream[Start+1] := FOutlineVertices[Face[1]];
      FIllustrationStream[Start+2] := FOutlineVertices[Face[2]];
    end
    else
    begin
      // 色付き頂点のみを渡し、カメラの光源による光沢を避ける。
      Move(FShadedSkin[Face[0]],FIllustrationStream[Start],SizeOf(TVertexColor));
      Move(FShadedSkin[Face[2]],FIllustrationStream[Start+1],SizeOf(TVertexColor));
      Move(FShadedSkin[Face[1]],FIllustrationStream[Start+2],SizeOf(TVertexColor));
    end;
  end;

begin
  Changed := GeometryChanged(Options);
  StyleChanged := FStyle <> Options.Style;
  HasOutline := Options.Style <> hdsReal;
  ReTint := Changed or StyleChanged or (FAlpha <> Alpha) or (FNailGloss <> Options.NailGloss) or
    (FColors.Skin <> Options.Colors.Skin) or (FColors.Nail <> Options.Colors.Nail) or
    (FColors.Crease <> Options.Colors.Crease) or (FColors.PalmCrease <> Options.Colors.PalmCrease);
  ReOrder := Changed or StyleChanged or (FSorted <> SortDepth) or
    (SortDepth and ((FAxis.X <> Axis.X) or (FAxis.Y <> Axis.Y) or (FAxis.Z <> Axis.Z)));
  if not (ReTint or ReOrder) then Exit;

  if ReTint then
  begin
    Palette := HandPalette(Options.Colors,Shape,Options.NailGloss);
    SetLength(FShadedSkin,Length(Render.Skin.Vertices));
    for I := 0 to High(FShadedSkin) do
    begin
      V := Render.Skin.Vertices[I];
      FShadedSkin[I] := MakeVertex(V.Position,V.Normal,ShadeHandVertex(V,Palette,Options.Style),Alpha);
    end;
  end;
  if HasOutline and (Changed or StyleChanged or (FAlpha <> Alpha)) then
  begin
    OutlineAlpha := 1;
    if Alpha < 1 then OutlineAlpha := 0.55;
    SetLength(FOutlineVertices,Length(Render.Skin.Vertices));
    for I := 0 to High(FOutlineVertices) do
    begin
      V := Render.Skin.Vertices[I];
      P := Add(V.Position,Scale(V.Normal,HandOutlineWidth*Shape.Size));
      FOutlineVertices[I] := Default(TVertexColor);
      FOutlineVertices[I].X := P.X;
      FOutlineVertices[I].Y := P.Y;
      FOutlineVertices[I].Z := P.Z;
      FOutlineVertices[I].A := OutlineAlpha;
    end;
  end;

  FaceCount := Length(Render.Skin.Triangles);
  DrawFaceCount := FaceCount;
  if HasOutline then Inc(DrawFaceCount,FaceCount);
  if ReOrder and SortDepth then
  begin
    SetLength(FDepthItems,DrawFaceCount);
    for I := 0 to FaceCount-1 do
    begin
      FDepthItems[I].Triangle := I;
      FDepthItems[I].Depth := Dot(Render.Centroids[I],Axis);
      FDepthItems[I].Outline := False;
      if HasOutline then
      begin
        Tri := Render.Skin.Triangles[I];
        Offset := FaceCount+I;
        FDepthItems[Offset].Triangle := I;
        FDepthItems[Offset].Depth := (OutlineDepth(Tri[0])+OutlineDepth(Tri[1])+OutlineDepth(Tri[2]))/3;
        FDepthItems[Offset].Outline := True;
      end;
    end;
    TArray.Sort<THandDepthItem>(FDepthItems,DepthComparer);
  end;

  if HasOutline then
  begin
    FStream := nil;
    SetLength(FIllustrationStream,DrawFaceCount*3);
    for I := 0 to DrawFaceCount-1 do
    begin
      if SortDepth then
      begin
        Index := FDepthItems[I].Triangle;
        OutlineFace := FDepthItems[I].Outline;
      end
      else
      begin
        Index := I mod FaceCount;
        OutlineFace := I < FaceCount;
      end;
      WriteIllustrationFace(Render.Skin.Triangles[Index],I*3,OutlineFace);
    end;
  end
  else
  begin
    FIllustrationStream := nil;
    FOutlineVertices := nil;
    SetLength(FStream,FaceCount*3);
    for I := 0 to FaceCount-1 do
    begin
      Index := I;
      if SortDepth then Index := FDepthItems[I].Triangle;
      Tri := Render.Skin.Triangles[Index];
      // 外向き法線を維持し、ホストの時計回りの表面へ変換する。
      FStream[I*3] := FShadedSkin[Tri[0]];
      FStream[I*3+1] := FShadedSkin[Tri[2]];
      FStream[I*3+2] := FShadedSkin[Tri[1]];
    end;
  end;
  FAxis := Axis;
  FSorted := SortDepth;
  FColors := Options.Colors;
  FAge := Options.Age;
  FSex := Options.Sex;
  FStyle := Options.Style;
  FAlpha := Alpha;
  FPose := Options.Pose;
  FHasEdit := Options.HasEdit;
  FEditPoses := Options.EditPoses;
  FPoseMix := Options.PoseMix;
  FNailGrowth := Options.NailGrowth;
  FNailGloss := Options.NailGloss;
  FArmLength := Options.ArmLength;
  FMirrored := Options.Mirrored;
  FValid := True;
end;

function Submit(Video: PFILTER_PROC_VIDEO; VertexType: Integer;
  Vertices: Pointer; VertexCount, Stride: Integer): Boolean;
var
  Offset, Count: Integer;
begin
  Offset := 0;
  while Offset < VertexCount do
  begin
    Count := Min(MaxDrawVertices,VertexCount-Offset);
    if not Video^.DrawPoly(VertexType,PByte(Vertices)+Offset*Stride,Count,nil) then Exit(False);
    Inc(Offset,Count);
  end;
  Result := True;
end;

function SubmitLit(Video: PFILTER_PROC_VIDEO; const Vertices: TArray<TVertexColorNorm>): Boolean;
begin
  Result := Submit(Video,VERTEX_TRIANGLE_COLOR_NORM,Pointer(Vertices),Length(Vertices),SizeOf(TVertexColorNorm));
end;

procedure THandRenderer.Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions;
  CameraAPIAvailable: Boolean);
var
  Output: TOBJECT_IMAGE_PARAM;
  Axis: TVec3;
  Alpha: Single;
  Shape: THandProportions;
  Render: PRenderHand;
  HasOutput, CameraDepth: Boolean;
begin
  if not Assigned(Video^.DrawPoly) or not Assigned(Video^.SetImageData) then Exit;
  Video^.SetImageData(@WhitePixel,1,1);
  Shape := HandProportions(Options.Age,Options.Sex);
  if Assigned(Video^.SetDefaultAnchor) then
    Video^.SetDefaultAnchor(Round(HandAnchorWidth*Shape.Size),
      Round(HandArmAnchorHeight(Options.ArmLength)*Shape.Size));
  HasOutput := Assigned(Video^.GetOutputImageParam) and
    Video^.GetOutputImageParam(nil,0,@Output,SizeOf(Output));
  if HasOutput and (Output.Alpha <= 0) then Exit;

  CameraDepth := (Video^.Object_^.Flag and ObjectFlagCameraTarget) <> 0;
  if CameraAPIAvailable and Assigned(Video^.GetCameraMode) then
    CameraDepth := Video^.GetCameraMode() <> 0;

  Axis := Vec(0,0,1);
  if HasOutput and not CameraDepth then Axis := DepthAxis(Output);
  Alpha := 1;
  if CameraDepth and Options.ShowBones then Alpha := CameraSkinAlpha;
  Render := ViewFor(Options,Shape);
  UpdateSkin(Options,Shape,Render^,Axis,not CameraDepth,Alpha);

  try
    if Assigned(Video^.SetCullingState) then Video^.SetCullingState(True);
    // 奥行きバッファが働くときは骨を先に描き、半透明の皮膚を重ねる。
    if CameraDepth and Options.ShowBones then
      if not SubmitLit(Video,Render^.Bones) then Exit;
    if Options.Style <> hdsReal then
    begin
      if not Submit(Video,VERTEX_TRIANGLE_COLOR,Pointer(FIllustrationStream),
        Length(FIllustrationStream),SizeOf(TVertexColor)) then Exit;
    end
    else if not SubmitLit(Video,FStream) then Exit;
    if not CameraDepth and Options.ShowBones then
      SubmitLit(Video,Render^.Bones);
  finally
    if Assigned(Video^.SetCullingState) then Video^.SetCullingState(False);
  end;
end;

end.
