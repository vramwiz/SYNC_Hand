unit Hand_Details;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 爪とシワを骨の基準位置で定義し、皮膚と同じ表面に色と浅い起伏を作る。

interface

uses
  Hand_Mesh;

type
  THandDetailKind = (dkNail, dkCrease, dkPalmCrease);
  THandDetail = record
    Kind: THandDetailKind;
    Joint: Integer;
    // 中心・制御点は Joint からのオフセット。爪の軸とシワの幅はモデル単位。
    Points: array[0..3] of TVec3;
    Axis, Across: TVec3;
    HalfLength, HalfWidth, Roundness, Strength: Single;
    NailExtension, NailGrowthRange, NailFingerDepth: Single;
    PalmSide: Boolean;
    procedure MirrorX;
  end;

  THandNailStyle = record
    // 幅は指の半幅に対する比、長さは末節の長さに対する半長の比。
    // Roundness=2 で楕円。値を大きくすると角丸の四角形に近づく。
    WidthRatio, LengthRatio, Roundness, TipExtensionRatio: Single;
  end;

  THandNailSample = record
    Vertex, Detail: Integer;
    RestPosition: TVec3;
    Along, Across, Side, DorsalDepth: Single;
  end;

function NailDetail(Joint: Integer; const Base, Tip: TVec3; FingerHalfWidth, FingerHalfDepth: Single;
  const Style: THandNailStyle): THandDetail;
function CreaseDetail(Joint: Integer; const A, B, C, D: TVec3; HalfWidth, Strength: Single;
  PalmSide: Boolean; Kind: THandDetailKind = dkCrease): THandDetail;

// 細部付近だけ面を細分化する。境界の中点を共有し、連続したメッシュを返す。
function RefineHandSurface(const Skin: THandMesh; const Details: TArray<THandDetail>;
  const JointPositions: TArray<TVec3>; out NailSamples: TArray<THandNailSample>): THandMesh;
// 基準の指先を使い、細分化済みの爪の領域だけを 0～1 の長さに更新する。
procedure ApplyNailGrowth(var Skin: THandMesh; const Details: TArray<THandDetail>;
  const Samples: TArray<THandNailSample>; Growth: Single);

implementation

uses
  System.Math, System.Generics.Collections;

const
  CurveSteps = 12;
  DetailEdgeLength = 0.96;

type
  TDetailSample = record
    Detail: THandDetail;
    Curve: array[0..CurveSteps] of TVec3;
    MinX, MaxX, MinY, MaxY: Single;
  end;

procedure THandDetail.MirrorX;
var
  I: Integer;
begin
  Axis.X := -Axis.X;
  Across.X := -Across.X;
  for I := 0 to High(Points) do Points[I].X := -Points[I].X;
end;

function NailDetail(Joint: Integer; const Base, Tip: TVec3; FingerHalfWidth, FingerHalfDepth: Single;
  const Style: THandNailStyle): THandDetail;
var
  Span: TVec3;
  SpanLength: Single;
begin
  Result := Default(THandDetail);
  Result.Kind := dkNail;
  Result.Joint := Joint;
  Span := Subtract(Tip,Base);
  Span.Z := 0;
  Result.Axis := Normalize(Span);
  Result.Across := Vec(-Result.Axis.Y,Result.Axis.X,0);
  Result.Points[0] := Scale(Span,0.64);
  Result.Points[0].Z := Tip.Z-Base.Z;
  Result.NailFingerDepth := FingerHalfDepth;
  SpanLength := Sqrt(Dot(Span,Span));
  Result.HalfLength := SpanLength*Style.LengthRatio;
  Result.NailExtension := SpanLength*Style.TipExtensionRatio;
  Result.NailGrowthRange := SpanLength*0.38;
  Result.HalfWidth := FingerHalfWidth*Style.WidthRatio;
  Result.Roundness := Style.Roundness;
end;

function CreaseDetail(Joint: Integer; const A, B, C, D: TVec3; HalfWidth, Strength: Single;
  PalmSide: Boolean; Kind: THandDetailKind): THandDetail;
begin
  Result := Default(THandDetail);
  Result.Kind := Kind;
  Result.Joint := Joint;
  Result.Points[0] := A;
  Result.Points[1] := B;
  Result.Points[2] := C;
  Result.Points[3] := D;
  Result.HalfWidth := HalfWidth;
  Result.Strength := Strength;
  Result.PalmSide := PalmSide;
end;

function Ease(Low, High, Value: Single): Single; inline;
var
  T: Single;
begin
  T := EnsureRange((Value-Low)/(High-Low),0.0,1.0);
  Result := T*T*(3-2*T);
end;

function PrepareSample(const Detail: THandDetail; const JointPosition: TVec3): TDetailSample;
var
  I: Integer;
  P: TVec3;
  T, S, RadiusX, RadiusY, ExtraReach: Single;
begin
  Result.Detail := Detail;
  for I := 0 to High(Detail.Points) do
    Result.Detail.Points[I] := Add(JointPosition,Detail.Points[I]);
  P := Result.Detail.Points[0];
  if Detail.Kind = dkNail then
  begin
    // 最大まで伸ばす場合に使う指先も、基準メッシュを作るときに細分化しておく。
    ExtraReach := Max(0.75*Detail.HalfLength,Detail.NailExtension+Detail.NailGrowthRange);
    P := Add(P,Scale(Detail.Axis,ExtraReach*0.5));
    RadiusX := Abs(Detail.Axis.X)*(Detail.HalfLength+ExtraReach*0.5)+
      Abs(Detail.Across.X)*Detail.HalfWidth*1.25+1;
    RadiusY := Abs(Detail.Axis.Y)*(Detail.HalfLength+ExtraReach*0.5)+
      Abs(Detail.Across.Y)*Detail.HalfWidth*1.25+1;
    Result.MinX := P.X-RadiusX;
    Result.MaxX := P.X+RadiusX;
    Result.MinY := P.Y-RadiusY;
    Result.MaxY := P.Y+RadiusY;
    Exit;
  end;
  Result.MinX := P.X;
  Result.MaxX := P.X;
  Result.MinY := P.Y;
  Result.MaxY := P.Y;
  for I := 0 to CurveSteps do
  begin
    T := I/CurveSteps;
    S := 1-T;
    P := Add(Add(Scale(Result.Detail.Points[0],S*S*S),Scale(Result.Detail.Points[1],3*S*S*T)),
      Add(Scale(Result.Detail.Points[2],3*S*T*T),Scale(Result.Detail.Points[3],T*T*T)));
    Result.Curve[I] := P;
    Result.MinX := Min(Result.MinX,P.X);
    Result.MaxX := Max(Result.MaxX,P.X);
    Result.MinY := Min(Result.MinY,P.Y);
    Result.MaxY := Max(Result.MaxY,P.Y);
  end;
  Result.MinX := Result.MinX-Detail.HalfWidth-1.4;
  Result.MaxX := Result.MaxX+Detail.HalfWidth+1.4;
  Result.MinY := Result.MinY-Detail.HalfWidth-1.4;
  Result.MaxY := Result.MaxY+Detail.HalfWidth+1.4;
end;

procedure ApplyNailGrowth(var Skin: THandMesh; const Details: TArray<THandDetail>;
  const Samples: TArray<THandNailSample>; Growth: Single);
var
  Sample: THandNailSample;
  Detail: ^THandDetail;
  Vertex: ^THandVertex;
  U, V, Outline, GrowthLength, PaintLength, TipShift, Along, Across, FreeEdge: Single;
begin
  for Sample in Samples do
  begin
    Detail := @Details[Sample.Detail];
    Vertex := @Skin.Vertices[Sample.Vertex];
    GrowthLength := Growth*Detail^.NailGrowthRange;
    // 甘皮の側を固定し、爪先側へ輪郭を伸ばす。
    PaintLength := 0.5*(Detail^.NailExtension+GrowthLength);
    U := (Sample.Along-PaintLength*0.5)/(Detail^.HalfLength+PaintLength*0.5);
    V := Sample.Across/(Detail^.HalfWidth*(1-0.12*EnsureRange(U,-1.0,1.0)));
    Vertex^.Nail := 0;
    Vertex^.NailTip := 0;
    Vertex^.NailGlint := 0;
    if (Abs(U) <= 1.1) and (Abs(V) <= 1.1) then
    begin
      Outline := Power(Power(Abs(U),Detail^.Roundness)+Power(Abs(V),Detail^.Roundness),
        1/Detail^.Roundness);
      Vertex^.Nail := Sample.Side*(1-Ease(0.88,1.04,Outline));
      Vertex^.NailTip := Vertex^.Nail*Ease(0.48,0.92,U)*(1+0.65*Growth);
      // 爪の曲面に沿った細長い反射を、爪の長さと一緒に変形させる。
      Vertex^.NailGlint := Vertex^.Nail*(1-Ease(0.36,1.0,
        Sqr((U+0.08)/0.59)+Sqr((V+0.28-0.12*U)/0.215)));
    end;
    // 伸びた爪先は指腹から離れた面に明るい縁を作る。
    Along := Sample.Along/Detail^.HalfLength;
    Across := Abs(Sample.Across/Detail^.HalfWidth);
    FreeEdge := Growth*Ease(0.75,1.27,Along)*Ease(-0.12,0.53,Sample.DorsalDepth)*
      (1-Ease(0.53,0.99,Across));
    Vertex^.Nail := Max(Vertex^.Nail,FreeEdge);
    Vertex^.NailTip := Max(Vertex^.NailTip,1.45*FreeEdge);

    // 深さと幅に応じて爪側だけを前へ出す。先端まで押し出し量を増やし、面の折り返しを抑える。
    TipShift := 0.32*Detail^.NailExtension*Sample.Side*Ease(0.4,1.05,Along)*
      (1-Ease(1.25,1.75,Along))*(1-Ease(0.50,1.20,Across))+
      0.39*GrowthLength*Ease(0.38,1.38,Along)*Ease(-0.20,0.78,Sample.DorsalDepth)*
      (1-Ease(0.55,1.20,Across));
    Vertex^.Position := Add(Sample.RestPosition,Scale(Vertex^.Normal,
      0.29*Vertex^.Nail-0.15*Max(Vertex^.Crease,Vertex^.PalmCrease)));
    if TipShift > 0 then
      Vertex^.Position := Add(Vertex^.Position,Scale(Detail^.Axis,TipShift));
  end;
end;

procedure ShadeCrease(var Vertex: THandVertex; const Sample: TDetailSample; Side: Single);
var
  I: Integer;
  U, VX, VY, DX, DY, D2, Best, T, Width, Fade, Coverage: Single;
begin
  Best := MaxSingle;
  T := 0;
  for I := 0 to CurveSteps-1 do
  begin
    VX := Sample.Curve[I+1].X-Sample.Curve[I].X;
    VY := Sample.Curve[I+1].Y-Sample.Curve[I].Y;
    DX := Vertex.Position.X-Sample.Curve[I].X;
    DY := Vertex.Position.Y-Sample.Curve[I].Y;
    U := EnsureRange((DX*VX+DY*VY)/Max(1E-6,Sqr(VX)+Sqr(VY)),0.0,1.0);
    D2 := Sqr(DX-U*VX)+Sqr(DY-U*VY);
    if D2 >= Best then Continue;
    Best := D2;
    T := (I+U)/CurveSteps;
  end;
  Fade := Ease(0,0.20,T)*(1-Ease(0.80,1,T));
  Width := Sample.Detail.HalfWidth*(0.58+0.42*Fade);
  Coverage := Sample.Detail.Strength*Side*Fade*(1-Ease(0.10,1,Sqrt(Best)/Width));
  if Sample.Detail.Kind = dkPalmCrease then
    Vertex.PalmCrease := Max(Vertex.PalmCrease,Coverage)
  else
    Vertex.Crease := Max(Vertex.Crease,Coverage);
end;

function RefineHandSurface(const Skin: THandMesh; const Details: TArray<THandDetail>;
  const JointPositions: TArray<TVec3>; out NailSamples: TArray<THandNailSample>): THandMesh;
var
  Samples: TArray<TDetailSample>;
  Vertices: TList<THandVertex>;
  Triangles: TList<THandTriangle>;
  EdgeVertices: TDictionary<UInt64,Integer>;
  Face: THandTriangle;
  I, J, NailCount: Integer;
  V: THandVertex;
  Sample: TDetailSample;
  Nail: THandNailSample;
  Delta: TVec3;
  Side, NormalZ, Along, Across, BestAcross, AcrossRatio, DorsalDepth: Single;

  function SplitLength(A, B: Integer): Single;
  var
    V1, V2: THandVertex;
    Delta: TVec3;
    S: TDetailSample;
    Z, X0, X1, Y0, Y1, Pad, LengthSquared: Single;
    J: Integer;
  begin
    Result := 0;
    V1 := Vertices[A];
    V2 := Vertices[B];
    Delta := Subtract(V2.Position,V1.Position);
    LengthSquared := Dot(Delta,Delta);
    if LengthSquared <= Sqr(DetailEdgeLength) then Exit;
    X0 := Min(V1.Position.X,V2.Position.X);
    X1 := Max(V1.Position.X,V2.Position.X);
    Y0 := Min(V1.Position.Y,V2.Position.Y);
    Y1 := Max(V1.Position.Y,V2.Position.Y);
    for S in Samples do
    begin
      if (X1 < S.MinX) or (X0 > S.MaxX) or (Y1 < S.MinY) or (Y0 > S.MaxY) then Continue;
      if S.Detail.Kind = dkNail then
      begin
        if (Min(V1.Position.Z,V2.Position.Z) <=
          S.Detail.Points[0].Z+0.20*S.Detail.NailFingerDepth) or
          (Min(V1.Normal.Z,V2.Normal.Z) < -0.12) then Exit(LengthSquared);
        Continue;
      end;
      if S.Detail.PalmSide then Z := Max(V1.Normal.Z,V2.Normal.Z)
      else Z := -Min(V1.Normal.Z,V2.Normal.Z);
      if Z <= 0.12 then Continue;

      // 掌の斜めの線は、曲線の区間に触れる辺だけを細かくする。
      Pad := S.Detail.HalfWidth+0.35;
      for J := 0 to CurveSteps-1 do
        if (X1+Pad >= Min(S.Curve[J].X,S.Curve[J+1].X)) and
          (X0-Pad <= Max(S.Curve[J].X,S.Curve[J+1].X)) and
          (Y1+Pad >= Min(S.Curve[J].Y,S.Curve[J+1].Y)) and
          (Y0-Pad <= Max(S.Curve[J].Y,S.Curve[J+1].Y)) then Exit(LengthSquared);
    end;
  end;

  function Midpoint(A, B: Integer): Integer;
  var
    Key: UInt64;
    V1, V2, M: THandVertex;
  begin
    Key := (UInt64(Min(A,B)) shl 32) or UInt64(Max(A,B));
    if EdgeVertices.TryGetValue(Key,Result) then Exit;
    V1 := Vertices[A];
    V2 := Vertices[B];
    M := Default(THandVertex);
    M.Position := Scale(Add(V1.Position,V2.Position),0.5);
    M.Normal := Normalize(Add(V1.Normal,V2.Normal));
    Result := Vertices.Add(M);
    EdgeVertices.Add(Key,Result);
  end;

  procedure AddFace(A, B, C: Integer);
  var
    AB, BC, CA: Single;
    M: Integer;
    Tri: THandTriangle;
  begin
    AB := SplitLength(A,B);
    BC := SplitLength(B,C);
    CA := SplitLength(C,A);
    if (AB = 0) and (BC = 0) and (CA = 0) then
    begin
      Tri[0] := A;
      Tri[1] := B;
      Tri[2] := C;
      Triangles.Add(Tri);
    end
    else if (AB >= BC) and (AB >= CA) then
    begin
      M := Midpoint(A,B);
      AddFace(A,M,C);
      AddFace(M,B,C);
    end
    else if BC >= CA then
    begin
      M := Midpoint(B,C);
      AddFace(A,B,M);
      AddFace(A,M,C);
    end
    else
    begin
      M := Midpoint(C,A);
      AddFace(A,B,M);
      AddFace(M,B,C);
    end;
  end;

begin
  SetLength(Samples,Length(Details));
  for I := 0 to High(Details) do
    Samples[I] := PrepareSample(Details[I],JointPositions[Details[I].Joint]);
  Vertices := TList<THandVertex>.Create;
  Triangles := nil;
  EdgeVertices := nil;
  try
    Triangles := TList<THandTriangle>.Create;
    EdgeVertices := TDictionary<UInt64,Integer>.Create;
    Vertices.AddRange(Skin.Vertices);
    for Face in Skin.Triangles do AddFace(Face[0],Face[1],Face[2]);
    Result.Vertices := Vertices.ToArray;
    Result.Triangles := Triangles.ToArray;
  finally
    EdgeVertices.Free;
    Triangles.Free;
    Vertices.Free;
  end;
  NailCount := 0;
  SetLength(NailSamples,Length(Result.Vertices));
  for I := 0 to High(Result.Vertices) do
  begin
    V := Result.Vertices[I];
    V.PalmTone := Max(0,V.Normal.Z);
    BestAcross := 1.25;
    Nail := Default(THandNailSample);
    Nail.Detail := -1;
    for J := 0 to High(Samples) do
    begin
      Sample := Samples[J];
      if (V.Position.X < Sample.MinX) or (V.Position.X > Sample.MaxX) or
        (V.Position.Y < Sample.MinY) or (V.Position.Y > Sample.MaxY) then Continue;
      NormalZ := V.Normal.Z;
      if not Sample.Detail.PalmSide then NormalZ := -NormalZ;
      Side := Ease(0.18,0.55,NormalZ);
      if Sample.Detail.Kind <> dkNail then
      begin
        if Side > 0 then ShadeCrease(V,Sample,Side);
        Continue;
      end;
      Delta := Subtract(V.Position,Sample.Detail.Points[0]);
      DorsalDepth := -Delta.Z/Sample.Detail.NailFingerDepth;
      if (Side <= 0) and (DorsalDepth <= -0.20) then Continue;
      Along := Dot(Delta,Sample.Detail.Axis);
      if (Along < -1.1*Sample.Detail.HalfLength) or
        (Along > 1.1*Sample.Detail.HalfLength+
          Max(0.75*Sample.Detail.HalfLength,Sample.Detail.NailExtension+Sample.Detail.NailGrowthRange)) then Continue;
      Across := Dot(Delta,Sample.Detail.Across);
      AcrossRatio := Abs(Across)/Sample.Detail.HalfWidth;
      if AcrossRatio >= BestAcross then Continue;
      BestAcross := AcrossRatio;
      Nail.Detail := J;
      Nail.Along := Along;
      Nail.Across := Across;
      Nail.Side := Side;
      Nail.DorsalDepth := DorsalDepth;
    end;
    if Nail.Detail >= 0 then
    begin
      Nail.Vertex := I;
      Nail.RestPosition := V.Position;
      NailSamples[NailCount] := Nail;
      Inc(NailCount);
    end
    else
      V.Position := Add(V.Position,Scale(V.Normal,-0.15*Max(V.Crease,V.PalmCrease)));
    Result.Vertices[I] := V;
  end;
  SetLength(NailSamples,NailCount);
  ApplyNailGrowth(Result,Details,NailSamples,0);
end;

end.
