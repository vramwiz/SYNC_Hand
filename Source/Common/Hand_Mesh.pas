unit Hand_Mesh;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// AviUtl2 と同じ X 右、Y 下、Z 奥の座標で、連続した立体の表面をメッシュ化する。

interface

type
  TVec3 = record
    X, Y, Z: Single;
  end;

  THandVertex = record
    Position, Normal: TVec3;
    Nail, NailTip, NailGlint, Crease, PalmCrease, PalmTone: Single;
  end;

  THandTriangle = array[0..2] of Integer;

  THandMesh = record
    Vertices: TArray<THandVertex>;
    Triangles: TArray<THandTriangle>;
    // 外向き法線と面の頂点順を保ったまま、原点を通る YZ 平面で反転する。
    procedure MirrorX;
  end;

  TSurfaceField = reference to function(const P: TVec3): Single;

function Vec(X, Y, Z: Single): TVec3; inline;
function Add(const A, B: TVec3): TVec3; inline;
function Subtract(const A, B: TVec3): TVec3; inline;
function Scale(const V: TVec3; Factor: Single): TVec3; inline;
function Dot(const A, B: TVec3): Single; inline;
function Cross(const A, B: TVec3): TVec3; inline;
function Normalize(const V: TVec3): TVec3;

// Field の負の領域を囲む面を生成する。境界の格子点はすべて立体の外側に置く。
function ExtractSurface(const Field: TSurfaceField; const MinPoint, MaxPoint: TVec3;
  Step: Single): THandMesh;

implementation

uses
  System.Math, System.Generics.Collections;

function Vec(X, Y, Z: Single): TVec3;
begin
  Result.X := X;
  Result.Y := Y;
  Result.Z := Z;
end;

function Add(const A, B: TVec3): TVec3;
begin
  Result := Vec(A.X+B.X,A.Y+B.Y,A.Z+B.Z);
end;

function Subtract(const A, B: TVec3): TVec3;
begin
  Result := Vec(A.X-B.X,A.Y-B.Y,A.Z-B.Z);
end;

function Scale(const V: TVec3; Factor: Single): TVec3;
begin
  Result := Vec(V.X*Factor,V.Y*Factor,V.Z*Factor);
end;

function Dot(const A, B: TVec3): Single;
begin
  Result := A.X*B.X+A.Y*B.Y+A.Z*B.Z;
end;

function Cross(const A, B: TVec3): TVec3;
begin
  Result := Vec(A.Y*B.Z-A.Z*B.Y,A.Z*B.X-A.X*B.Z,A.X*B.Y-A.Y*B.X);
end;

function Normalize(const V: TVec3): TVec3;
var
  LengthSquared: Single;
begin
  LengthSquared := Dot(V,V);
  if LengthSquared < 1E-12 then Exit(Vec(0,0,0));
  Result := Scale(V,1/Sqrt(LengthSquared));
end;

procedure THandMesh.MirrorX;
var
  I, Index: Integer;
begin
  for I := 0 to High(Vertices) do
  begin
    Vertices[I].Position.X := -Vertices[I].Position.X;
    Vertices[I].Normal.X := -Vertices[I].Normal.X;
  end;
  for I := 0 to High(Triangles) do
  begin
    Index := Triangles[I][1];
    Triangles[I][1] := Triangles[I][2];
    Triangles[I][2] := Index;
  end;
end;

function ExtractSurface(const Field: TSurfaceField; const MinPoint, MaxPoint: TVec3;
  Step: Single): THandMesh;
const
  Edges: array[0..11,0..1] of Integer = (
    (0,1),(2,3),(4,5),(6,7),(0,2),(1,3),(4,6),(5,7),(0,4),(1,5),(2,6),(3,7));
  NormalStep = 0.35;
var
  Values: TArray<Single>;
  CellVertices: TArray<Integer>;
  Vertices: TList<THandVertex>;
  Triangles: TList<THandTriangle>;
  Offsets: array[0..7] of Integer;
  CornerPositions: array[0..7] of TVec3;
  SX, SY, SZ, StrideZ, X, Y, Z, I, J, K, A, B, Base, Inside, Hits: Integer;
  Origin, P, Sum: TVec3;
  Vertex: THandVertex;
  V0, V1: Single;

  function GridPoint(X, Y, Z: Integer): TVec3;
  begin
    Result := Add(MinPoint,Vec(X*Step,Y*Step,Z*Step));
  end;

  procedure AddQuad(Index, Along, Across1, Across2: Integer);
  var
    First, Second, Third, Fourth, Temp: Integer;
    Tri: THandTriangle;
  begin
    if (Values[Index] < 0) = (Values[Index+Along] < 0) then Exit;
    First := CellVertices[Index];
    Second := CellVertices[Index-Across1];
    Third := CellVertices[Index-Across1-Across2];
    Fourth := CellVertices[Index-Across2];
    if Values[Index] >= 0 then
    begin
      Temp := Second;
      Second := Fourth;
      Fourth := Temp;
    end;
    Tri[0] := First;
    Tri[1] := Second;
    Tri[2] := Third;
    Triangles.Add(Tri);
    Tri[1] := Third;
    Tri[2] := Fourth;
    Triangles.Add(Tri);
  end;

begin
  SX := Ceil((MaxPoint.X-MinPoint.X)/Step)+1;
  SY := Ceil((MaxPoint.Y-MinPoint.Y)/Step)+1;
  SZ := Ceil((MaxPoint.Z-MinPoint.Z)/Step)+1;
  StrideZ := SX*SY;
  SetLength(Values,StrideZ*SZ);
  SetLength(CellVertices,Length(Values));
  Vertices := TList<THandVertex>.Create;
  try
    Triangles := TList<THandTriangle>.Create;
    try
      for I := 0 to 7 do
      begin
        X := I and 1;
        Y := (I shr 1) and 1;
        Z := (I shr 2) and 1;
        Offsets[I] := X+Y*SX+Z*StrideZ;
        CornerPositions[I] := Vec(X*Step,Y*Step,Z*Step);
      end;
      for Z := 0 to SZ-1 do
        for Y := 0 to SY-1 do
          for X := 0 to SX-1 do
            Values[X+Y*SX+Z*StrideZ] := Field(GridPoint(X,Y,Z));

      Vertex := Default(THandVertex);
      // 各セルの符号が変わる辺を平均し、1セルに1つの共有頂点を置く。
      for Z := 0 to SZ-2 do
        for Y := 0 to SY-2 do
          for X := 0 to SX-2 do
          begin
            Base := X+Y*SX+Z*StrideZ;
            Inside := 0;
            for I := 0 to 7 do
              if Values[Base+Offsets[I]] < 0 then Inc(Inside);
            if (Inside = 0) or (Inside = 8) then Continue;
            Hits := 0;
            Sum := Vec(0,0,0);
            for I := 0 to High(Edges) do
            begin
              A := Edges[I,0];
              B := Edges[I,1];
              V0 := Values[Base+Offsets[A]];
              V1 := Values[Base+Offsets[B]];
              if (V0 < 0) = (V1 < 0) then Continue;
              Sum := Add(Sum,Add(CornerPositions[A],Scale(
                Subtract(CornerPositions[B],CornerPositions[A]),V0/(V0-V1))));
              Inc(Hits);
            end;
            Origin := GridPoint(X,Y,Z);
            P := Add(Origin,Scale(Sum,1/Hits));
            Vertex.Position := P;
            Vertex.Normal := Normalize(Vec(
              Field(Add(P,Vec(NormalStep,0,0)))-Field(Add(P,Vec(-NormalStep,0,0))),
              Field(Add(P,Vec(0,NormalStep,0)))-Field(Add(P,Vec(0,-NormalStep,0))),
              Field(Add(P,Vec(0,0,NormalStep)))-Field(Add(P,Vec(0,0,-NormalStep)))));
            CellVertices[Base] := Vertices.Add(Vertex);
          end;

      // 符号が変わる格子辺を囲む4セルを面としてつなぐ。隣の面と頂点 ID を共有する。
      for K := 1 to SZ-2 do
        for J := 1 to SY-2 do
          for I := 1 to SX-2 do
          begin
            Base := I+J*SX+K*StrideZ;
            AddQuad(Base,1,SX,StrideZ);
            AddQuad(Base,SX,StrideZ,1);
            AddQuad(Base,StrideZ,1,SX);
          end;
      Result.Vertices := Vertices.ToArray;
      Result.Triangles := Triangles.ToArray;
    finally
      Triangles.Free;
    end;
  finally
    Vertices.Free;
  end;
end;

end.
