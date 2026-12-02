unit Hand_Renderer;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 手と検証用の関節メッシュを、標準描画の座標系で AviUtl2 の DrawPoly に送る。

interface

uses
  AviUtl2FilterTypes, Hand_Mesh;

type
  THandDepthItem = record
    Triangle: Integer;
    Depth: Single;
  end;

  THandDrawOptions = record
    ShowBones, Mirrored: Boolean;
    Color: Cardinal; // $RRGGBB
  end;

  // 各エフェクトの色・視線に対応する送出頂点を保持する。
  THandRenderer = class
  private
    FShadedSkin, FStream: TArray<TVertexColorNorm>;
    FDepthItems: TArray<THandDepthItem>;
    FAxis: TVec3;
    FColor: Cardinal;
    FAlpha: Single;
    FMirrored, FSorted, FValid: Boolean;
    procedure UpdateSkin(const Options: THandDrawOptions; const Axis: TVec3;
      SortDepth: Boolean; Alpha: Single);
  public
    // Video は呼び出し中だけ借用する。ホストの変換でポリゴンを描画する。
    procedure Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions;
      CameraAPIAvailable: Boolean);
  end;

const
  DefaultHandColor = $EDB89F;

// DLL が所有する読み取り専用の描画用頂点を生成し、終了時に解放する。
procedure PrepareHandRenderer;
procedure ReleaseHandRenderer;

implementation

uses
  System.Math, System.Generics.Collections, System.Generics.Defaults,
  Hand_Model;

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
  TRenderHand = record
    Skin: THandMesh;
    Centroids: TArray<TVec3>;
    Bones: TArray<TVertexColorNorm>;
  end;

var
  Hands: array[Boolean] of TRenderHand;
  DepthComparer: IComparer<THandDepthItem>;

function CompareDepth(const A, B: THandDepthItem): Integer;
begin
  if A.Depth > B.Depth then Exit(-1);
  if A.Depth < B.Depth then Exit(1);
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

function ShadeHandVertex(const V: THandVertex; const Base: TVec3): TVec3;
var
  Light, Palm, Shade: Single;
  Nail: TVec3;
begin
  Palm := Max(0,V.Normal.Z);
  Result := Vec(Base.X+0.07*Palm*(1-Base.X),Base.Y+0.065*Palm*(1-Base.Y),
    Base.Z+0.071*Palm*(1-Base.Z));
  if V.Nail > 0 then
  begin
    Nail := Add(Scale(Base,0.73),Vec(0.267,0.244,0.239));
    Result := Add(Scale(Result,1-V.Nail),Scale(Nail,V.Nail));
    Result := Add(Scale(Result,1-0.23*V.NailTip),
      Scale(Vec(0.994,0.960,0.932),0.23*V.NailTip));
  end;

  Light := 0.68+0.32*Max(0,Dot(V.Normal,KeyLight))+
    0.25*Max(0,Dot(V.Normal,FillLight));
  Shade := Min(1.0,Light)*(1-0.30*V.Crease);
  Result := Scale(Result,Shade);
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

function PrepareBones(const Joints: TArray<THandJoint>): TArray<TVertexColorNorm>;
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
      V0 := TubeVertex(A,U,V,Angle1,1.35);
      V1 := TubeVertex(A,U,V,Angle2,1.35);
      V2 := TubeVertex(B,U,V,Angle2,1.35);
      V3 := TubeVertex(B,U,V,Angle1,1.35);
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
procedure PrepareHandRenderer;
var
  Hand: THandModel;
begin
  if Assigned(DepthComparer) then Exit;
  Hand := BuildHandModel;
  PrepareSkin(Hands[False],Hand.Skin);
  Hands[False].Bones := PrepareBones(Hand.Joints);
  // 反転側は生成済みの表面と面の向きを反転する。色は反転後の法線で計算する。
  Hand.Skin.Vertices := Copy(Hand.Skin.Vertices);
  Hand.Skin.Triangles := Copy(Hand.Skin.Triangles);
  Hand.MirrorX;
  PrepareSkin(Hands[True],Hand.Skin);
  Hands[True].Bones := MirrorBones(Hands[False].Bones);
  DepthComparer := TComparer<THandDepthItem>.Construct(CompareDepth);
end;

procedure ReleaseHandRenderer;
begin
  Hands[False] := Default(TRenderHand);
  Hands[True] := Default(TRenderHand);
  DepthComparer := nil;
end;

function DepthAxis(const Output: TOBJECT_IMAGE_PARAM): TVec3;
var
  SX, CX, SY, CY: Double;
begin
  SinCos(DegToRad(Output.RX),SX,CX);
  SinCos(DegToRad(Output.RY),SY,CY);
  Result := Normalize(Vec(-SY*Output.SX,SX*CY*Output.SY,CX*CY*Output.SZ));
end;

procedure THandRenderer.UpdateSkin(const Options: THandDrawOptions; const Axis: TVec3;
  SortDepth: Boolean; Alpha: Single);
var
  Render: ^TRenderHand;
  I, Index: Integer;
  Base: TVec3;
  Tri: THandTriangle;
  V: THandVertex;
  ReTint, ReOrder: Boolean;
begin
  Render := @Hands[Options.Mirrored];
  ReTint := not FValid or (FColor <> Options.Color) or (FAlpha <> Alpha) or
    (FMirrored <> Options.Mirrored);
  ReOrder := not FValid or (FMirrored <> Options.Mirrored) or (FSorted <> SortDepth) or
    (SortDepth and ((FAxis.X <> Axis.X) or (FAxis.Y <> Axis.Y) or (FAxis.Z <> Axis.Z)));
  if not (ReTint or ReOrder) then Exit;

  if ReTint then
  begin
    Base := Vec(((Options.Color shr 16) and $FF)/255,((Options.Color shr 8) and $FF)/255,
      (Options.Color and $FF)/255);
    SetLength(FShadedSkin,Length(Render^.Skin.Vertices));
    for I := 0 to High(FShadedSkin) do
    begin
      V := Render^.Skin.Vertices[I];
      FShadedSkin[I] := MakeVertex(V.Position,V.Normal,ShadeHandVertex(V,Base),Alpha);
    end;
  end;
  if ReOrder and SortDepth then
  begin
    SetLength(FDepthItems,Length(Render^.Centroids));
    for I := 0 to High(FDepthItems) do
    begin
      FDepthItems[I].Triangle := I;
      FDepthItems[I].Depth := Dot(Render^.Centroids[I],Axis);
    end;
    TArray.Sort<THandDepthItem>(FDepthItems,DepthComparer);
  end;

  SetLength(FStream,Length(Render^.Skin.Triangles)*3);
  for I := 0 to High(Render^.Skin.Triangles) do
  begin
    Index := I;
    if SortDepth then Index := FDepthItems[I].Triangle;
    Tri := Render^.Skin.Triangles[Index];
    // 外向き法線を維持し、ホストの時計回りの表面へ変換する。
    FStream[I*3] := FShadedSkin[Tri[0]];
    FStream[I*3+1] := FShadedSkin[Tri[2]];
    FStream[I*3+2] := FShadedSkin[Tri[1]];
  end;
  FAxis := Axis;
  FSorted := SortDepth;
  FColor := Options.Color;
  FAlpha := Alpha;
  FMirrored := Options.Mirrored;
  FValid := True;
end;

function Submit(Video: PFILTER_PROC_VIDEO; const Vertices: TArray<TVertexColorNorm>): Boolean;
var
  Offset, Count: Integer;
begin
  Offset := 0;
  while Offset < Length(Vertices) do
  begin
    Count := Min(MaxDrawVertices,Length(Vertices)-Offset);
    if not Video^.DrawPoly(VERTEX_TRIANGLE_COLOR_NORM,@Vertices[Offset],Count,nil) then
      Exit(False);
    Inc(Offset,Count);
  end;
  Result := True;
end;

procedure THandRenderer.Draw(Video: PFILTER_PROC_VIDEO; const Options: THandDrawOptions;
  CameraAPIAvailable: Boolean);
var
  Output: TOBJECT_IMAGE_PARAM;
  Axis: TVec3;
  Alpha: Single;
  HasOutput, CameraDepth: Boolean;
begin
  if not Assigned(Video^.DrawPoly) or not Assigned(Video^.SetImageData) then Exit;
  Video^.SetImageData(@WhitePixel,1,1);
  if Assigned(Video^.SetDefaultAnchor) then
    Video^.SetDefaultAnchor(HandAnchorWidth,HandAnchorHeight);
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
  UpdateSkin(Options,Axis,not CameraDepth,Alpha);

  try
    if Assigned(Video^.SetCullingState) then Video^.SetCullingState(True);
    // 奥行きバッファが働くときは骨を先に描き、半透明の皮膚を重ねる。
    if CameraDepth and Options.ShowBones then
      if not Submit(Video,Hands[Options.Mirrored].Bones) then Exit;
    if not Submit(Video,FStream) then Exit;
    if not CameraDepth and Options.ShowBones then
      Submit(Video,Hands[Options.Mirrored].Bones);
  finally
    if Assigned(Video^.SetCullingState) then Video^.SetCullingState(False);
  end;
end;

end.
