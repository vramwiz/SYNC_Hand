unit Hand_Model;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 片手の基準姿勢、関節階層、前腕から指先までつながる皮膚メッシュを組み立てる。

interface

uses
  Hand_Mesh, Hand_Details;

type
  THandSex = (hsMale, hsFemale);
  THandAge = (haInfant, haToddler, haGradeSchool, haTeen, haAdult, haSenior);
  THandProportions = record
    Age: THandAge;
    Size, PalmWidth, WristWidth, Thickness: Single;
    FingerLength, FingerWidth, Roundness, KnuckleRelief: Single;
    CreaseStrength, PalmCreaseStrength, NailSlenderness, SkinLight, GripRoom: Single;
  end;

  THandDigit = (hdThumb, hdIndex, hdMiddle, hdRing, hdLittle);
  THandJointKind = (hjForearmEnd, hjWrist, hjMetacarpalBase, hjKnuckle, hjInterphalangeal, hjTip);
  THandJoint = record
    Parent: Integer;  // 前腕の端（根）だけ -1。ほかは配列内の親のインデックス。
    Digit: THandDigit;  // 前腕と手首を除く。
    Kind: THandJointKind;
    Position: TVec3;  // バインド姿勢のモデル座標。
  end;
  THandDigitWeights = array[THandDigit] of Single;
  THandModel = record
    Skin: THandMesh;
    Joints: TArray<THandJoint>;
    GripRoom: Single;
    Details: TArray<THandDetail>;
    NailSamples: TArray<THandNailSample>;
    DigitWeights: TArray<THandDigitWeights>; // 頂点と同順。各指以外の残りは掌に追従。
    // 反転はこのモデルが所有する配列に適用する。
    procedure MirrorX;
    // Growth は 0～1。共有モデルの頂点を複製してから爪先を変形する。
    procedure SetNailGrowth(Growth: Single);
    // 基準モデルの前腕と根のボーンを LengthPercent（0～100）に合わせて変形する。
    procedure SetArmLength(LengthPercent: Single);
  end;

const
  HandAnchorWidth = 204;
  HandAnchorHeight = 604;
  DefaultArmLength = 50;

// 基準の前腕端からの増減をモデル座標で返す。アンカーと編集プレビューに使う。
function HandArmSpanDelta(LengthPercent: Single): Single;
function HandArmAnchorHeight(LengthPercent: Single): Single;

// DLL 初期化時に右手を生成する。Mirror は同じモデルと関節を左右反転する。
function HandProportions(Age: THandAge; Sex: THandSex): THandProportions;
function BuildHandModel(Mirror: Boolean = False): THandModel; overload;
// 指の相対長はプロファイルの既定値を調整してから渡せる。
function BuildHandModel(const Shape: THandProportions; Mirror: Boolean = False): THandModel; overload;

implementation

uses
  System.Math, System.SysUtils, System.Generics.Collections;

type
  TSection = record
    Center: TVec3;
    HalfWidth, HalfDepth: Single;
  end;

  TDigitSections = array[0..3] of TSection;
  THandFingerSections = array[THandDigit] of TDigitSections;

  // 断面はロフト軸に直交する XY 平面上の横方向と Z 方向に広がる。
  TProfile = array[0..3] of Single;
  TLoftSection = record
    Along: Single;
    Shape, Slope: TProfile;  // 横・奥行の中心位置、半幅、半厚。
  end;
  TLoft = record
    Base, Axis, Across: TVec3;
    BaseCap, TipCap: Single;
    Sections: TArray<TLoftSection>;
    MinPoint, MaxPoint: TVec3;
  end;

const
  // 手の甲が手前（Z 負）。掌は指の付け根にかけて広く、手首へ向かって絞る。
  // 前腕から手首を経由して掌に至る断面。原点は手側の従来の位置に置く。
  PalmSections: array[0..8] of TSection = (
    (Center:(X:4; Y:291; Z:2); HalfWidth:42; HalfDepth:24),
    (Center:(X:3.5; Y:237; Z:1); HalfWidth:40; HalfDepth:21.5),
    (Center:(X:5; Y:181; Z:0); HalfWidth:36.5; HalfDepth:18),
    (Center:(X:7; Y:146; Z:1); HalfWidth:33; HalfDepth:14),
    (Center:(X:8; Y:123; Z:0); HalfWidth:33; HalfDepth:15.5),
    (Center:(X:8; Y:92; Z:2); HalfWidth:41; HalfDepth:20),
    (Center:(X:9; Y:58; Z:1); HalfWidth:55; HalfDepth:23),
    (Center:(X:10; Y:22; Z:0); HalfWidth:59; HalfDepth:21),
    (Center:(X:9; Y:-6; Z:-2); HalfWidth:54; HalfDepth:17));

  ThumbPad: array[0..2] of TSection = (
    (Center:(X:-12; Y:101; Z:6); HalfWidth:16; HalfDepth:13),
    (Center:(X:-28; Y:72; Z:8); HalfWidth:23; HalfDepth:18),
    (Center:(X:-37; Y:42; Z:9); HalfWidth:17; HalfDepth:13));

  // 母指は CMC、MCP、IP の順。他の4指は MCP、PIP、DIP の順。
  FingerSections: array[THandDigit,0..3] of TSection = (
    ((Center:(X:-22; Y:83; Z:8); HalfWidth:19; HalfDepth:17),
     (Center:(X:-53; Y:34; Z:9); HalfWidth:15; HalfDepth:14),
     (Center:(X:-69; Y:-3; Z:12); HalfWidth:12.4; HalfDepth:11),
     (Center:(X:-78; Y:-26; Z:15); HalfWidth:10.4; HalfDepth:9)),
    ((Center:(X:-31; Y:-10; Z:-3); HalfWidth:14.6; HalfDepth:13),
     (Center:(X:-37; Y:-64; Z:-4); HalfWidth:13; HalfDepth:11),
     (Center:(X:-41; Y:-99; Z:-1); HalfWidth:11.2; HalfDepth:9),
     (Center:(X:-42; Y:-123; Z:2); HalfWidth:10.5; HalfDepth:8)),
    ((Center:(X:0; Y:-15; Z:-5); HalfWidth:14.8; HalfDepth:14),
     (Center:(X:-1; Y:-77; Z:-6); HalfWidth:13; HalfDepth:11.5),
     (Center:(X:0; Y:-113; Z:-4); HalfWidth:11.5; HalfDepth:9.5),
     (Center:(X:1; Y:-139; Z:0); HalfWidth:10.7; HalfDepth:8.6)),
    ((Center:(X:28; Y:-10; Z:-4); HalfWidth:13.9; HalfDepth:12.5),
     (Center:(X:33; Y:-67; Z:-3); HalfWidth:12; HalfDepth:10.3),
     (Center:(X:38; Y:-99; Z:0); HalfWidth:10.5; HalfDepth:8.8),
     (Center:(X:40; Y:-123; Z:3); HalfWidth:10; HalfDepth:7.8)),
    ((Center:(X:54; Y:0; Z:0); HalfWidth:12; HalfDepth:11.2),
     (Center:(X:62; Y:-39; Z:1); HalfWidth:10.3; HalfDepth:9.5),
     (Center:(X:67; Y:-64; Z:4); HalfWidth:8.9; HalfDepth:8.2),
     (Center:(X:70; Y:-82; Z:7); HalfWidth:8.5; HalfDepth:7.4)));

  MetacarpalBases: array[hdIndex..hdLittle] of TVec3 = (
    (X:-11; Y:93; Z:0), (X:3; Y:91; Z:-1),
    (X:18; Y:93; Z:0), (X:30; Y:87; Z:2));
  ForearmEnd: TVec3 = (X:4; Y:283; Z:2);
  Wrist: TVec3 = (X:7; Y:125; Z:0);
  ForearmSurfaceLength = 173; // 手首から基準の前腕の切り口まで。
  FingerBaseCaps: array[THandDigit] of Single = (15,20,23,20,20);
  FingerTipCaps: array[THandDigit] of Single = (10,10,11,10,9);

function HandProportions(Age: THandAge; Sex: THandSex): THandProportions;
const
  ByAge: array[THandAge] of THandProportions = (
    (Age:haInfant; Size:0.43; PalmWidth:1.09; WristWidth:1.05; Thickness:1.19;
     FingerLength:0.67; FingerWidth:1.145; Roundness:1.0; KnuckleRelief:-0.036;
     CreaseStrength:0.20; PalmCreaseStrength:0.014; NailSlenderness:0; SkinLight:0; GripRoom:1.0),
    (Age:haToddler; Size:0.56; PalmWidth:1.06; WristWidth:1.00; Thickness:1.13;
     FingerLength:0.77; FingerWidth:1.115; Roundness:0.76; KnuckleRelief:-0.023;
     CreaseStrength:0.33; PalmCreaseStrength:0.022; NailSlenderness:0; SkinLight:0; GripRoom:0.78),
    (Age:haGradeSchool; Size:0.73; PalmWidth:0.995; WristWidth:0.91; Thickness:1.01;
     FingerLength:0.91; FingerWidth:1.07; Roundness:0.43; KnuckleRelief:0;
     CreaseStrength:0.61; PalmCreaseStrength:0.040; NailSlenderness:0; SkinLight:0; GripRoom:0.35),
    (Age:haTeen; Size:0.89; PalmWidth:0.97; WristWidth:0.94; Thickness:0.96;
     FingerLength:0.975; FingerWidth:1.015; Roundness:0.14; KnuckleRelief:0;
     CreaseStrength:0.82; PalmCreaseStrength:0.057; NailSlenderness:0; SkinLight:0; GripRoom:0.1),
    (Age:haAdult; Size:1; PalmWidth:1; WristWidth:1; Thickness:1;
     FingerLength:1; FingerWidth:1; Roundness:0; KnuckleRelief:0;
     CreaseStrength:1; PalmCreaseStrength:0.075; NailSlenderness:0; SkinLight:0; GripRoom:0),
    (Age:haSenior; Size:0.99; PalmWidth:0.97; WristWidth:0.95; Thickness:0.89;
     FingerLength:0.99; FingerWidth:0.96; Roundness:0; KnuckleRelief:0.14;
     CreaseStrength:1.66; PalmCreaseStrength:1.0; NailSlenderness:0; SkinLight:0; GripRoom:0));
  SexContrast: array[THandAge] of Single = (0.10,0.19,0.43,0.76,1,1);
var
  S: Single;
begin
  Result := ByAge[Age];
  if Sex = hsMale then Exit;
  S := SexContrast[Age];
  Result.Size := Result.Size*(1-0.065*S);
  Result.PalmWidth := Result.PalmWidth*(1-0.075*S);
  Result.WristWidth := Result.WristWidth*(1-0.095*S);
  Result.Thickness := Result.Thickness*(1-0.08*S);
  Result.FingerWidth := Result.FingerWidth*(1-0.12*S);
  Result.Roundness := Result.Roundness+0.20*S;
  Result.KnuckleRelief := Result.KnuckleRelief*(1-0.38*S);
  Result.CreaseStrength := Result.CreaseStrength*(1-0.37*S);
  Result.PalmCreaseStrength := Result.PalmCreaseStrength*(1-0.22*S);
  Result.NailSlenderness := S;
  Result.SkinLight := 0.20+0.15*S;
end;

function WidthFactor(const Shape: THandProportions; Y: Single): Single;
var
  WristBlend: Single;
begin
  WristBlend := EnsureRange((Y-70)/66,0.0,1.0);
  WristBlend := WristBlend*WristBlend*(3-2*WristBlend);
  Result := Shape.PalmWidth+(Shape.WristWidth-Shape.PalmWidth)*WristBlend;
end;

function ShapePalmPoint(const Shape: THandProportions; const P: TVec3): TVec3;
var
  Width: Single;
begin
  Result := P;
  Width := WidthFactor(Shape,P.Y);
  if Width <> 1 then Result.X := Wrist.X+(P.X-Wrist.X)*Width;
  Result.Z := P.Z*Shape.Thickness;
end;

function ShapePalmSection(const Shape: THandProportions; const Section: TSection): TSection;
begin
  Result := Section;
  Result.Center := ShapePalmPoint(Shape,Section.Center);
  Result.HalfWidth := Section.HalfWidth*WidthFactor(Shape,Section.Center.Y);
  Result.HalfDepth := Section.HalfDepth*Shape.Thickness;
end;

function DigitLength(const Shape: THandProportions; Digit: THandDigit): Single;
begin
  Result := Shape.FingerLength;
  if Digit = hdThumb then Result := 0.25+0.75*Result;
end;

procedure ShapeFinger(const Shape: THandProportions; Digit: THandDigit; var Sections: TDigitSections);
var
  I: Integer;
  Root, Center: TVec3;
  LengthFactor, Rounded, Relief: Single;
begin
  LengthFactor := DigitLength(Shape,Digit);
  Root := ShapePalmPoint(Shape,FingerSections[Digit,0].Center);
  for I := 0 to High(Sections) do
  begin
    Sections[I] := FingerSections[Digit,I];
    Center := ShapePalmPoint(Shape,Sections[I].Center);
    if LengthFactor <> 1 then Center := Add(Root,Scale(Subtract(Center,Root),LengthFactor));
    Sections[I].Center := Center;

    // 乳幼児は指先まで太さを残し、節をわずかに絞る。高齢者は節が張り出す。
    Rounded := 1+Shape.Roundness*(I/3)*0.075;
    Relief := 1;
    if I in [1,2] then Relief := 1+Shape.KnuckleRelief;
    Sections[I].HalfWidth := Sections[I].HalfWidth*Shape.FingerWidth*Rounded*Relief;
    Sections[I].HalfDepth := Sections[I].HalfDepth*Shape.FingerWidth*Shape.Thickness*Rounded*
      (1+0.55*(Relief-1));
  end;
end;

function MakeLoft(const Sections: array of TSection; BaseCap, TipCap: Single): TLoft;
var
  Delta, Center: TVec3;
  I, J, Previous, Next: Integer;
  Extent: Single;
begin
  Result.Base := Sections[0].Center;
  Delta := Subtract(Sections[High(Sections)].Center,Result.Base);
  Result.Axis := Normalize(Vec(Delta.X,Delta.Y,0));
  Result.Across := Vec(-Result.Axis.Y,Result.Axis.X,0);
  Result.BaseCap := BaseCap;
  Result.TipCap := TipCap;
  Result.MinPoint := Result.Base;
  Result.MaxPoint := Result.Base;
  SetLength(Result.Sections,Length(Sections));
  for I := 0 to High(Sections) do
  begin
    Center := Sections[I].Center;
    Delta := Subtract(Center,Result.Base);
    Result.Sections[I].Along := Dot(Delta,Result.Axis);
    Result.Sections[I].Shape[0] := Dot(Delta,Result.Across);
    Result.Sections[I].Shape[1] := Center.Z;
    Result.Sections[I].Shape[2] := Sections[I].HalfWidth;
    Result.Sections[I].Shape[3] := Sections[I].HalfDepth;
    // 範囲外サンプルの断面計算を省く。余白には接続部のブレンドも含む。
    Extent := Max(Max(BaseCap,TipCap),Sections[I].HalfWidth)+24;
    Result.MinPoint.X := Min(Result.MinPoint.X,Center.X-Extent);
    Result.MinPoint.Y := Min(Result.MinPoint.Y,Center.Y-Extent);
    Result.MinPoint.Z := Min(Result.MinPoint.Z,Center.Z-Sections[I].HalfDepth-8);
    Result.MaxPoint.X := Max(Result.MaxPoint.X,Center.X+Extent);
    Result.MaxPoint.Y := Max(Result.MaxPoint.Y,Center.Y+Extent);
    Result.MaxPoint.Z := Max(Result.MaxPoint.Z,Center.Z+Sections[I].HalfDepth+8);
  end;
  // 中間の断面位置と半径を連続した接線でつなぐ。両端は丸いキャップと接線を共有する。
  for I := 1 to High(Sections)-1 do
  begin
    Previous := I-1;
    Next := I+1;
    for J := 0 to High(TProfile) do
      Result.Sections[I].Slope[J] := (Result.Sections[Next].Shape[J]-
        Result.Sections[Previous].Shape[J])/(Result.Sections[Next].Along-
        Result.Sections[Previous].Along);
  end;
end;

function LoftField(const Loft: TLoft; const P: TVec3): Single;
var
  Along, Across, Cap, T, T2, Span, H00, H10, H01, H11: Single;
  Shape: TProfile;
  Delta: TVec3;
  First, Last: ^TLoftSection;
  I: Integer;
begin
  if (P.X < Loft.MinPoint.X) or (P.X > Loft.MaxPoint.X) or
    (P.Y < Loft.MinPoint.Y) or (P.Y > Loft.MaxPoint.Y) or
    (P.Z < Loft.MinPoint.Z) or (P.Z > Loft.MaxPoint.Z) then Exit(24);
  Delta := Subtract(P,Loft.Base);
  Along := Dot(Delta,Loft.Axis);
  Across := Dot(Delta,Loft.Across);
  Last := @Loft.Sections[High(Loft.Sections)];
  Cap := 0;
  if Along <= 0 then
  begin
    Shape := Loft.Sections[0].Shape;
    Cap := Along/Loft.BaseCap;
  end
  else if Along >= Last^.Along then
  begin
    Shape := Last^.Shape;
    Cap := (Along-Last^.Along)/Loft.TipCap;
  end
  else
  begin
    I := 1;
    while Along > Loft.Sections[I].Along do Inc(I);
    First := @Loft.Sections[I-1];
    Last := @Loft.Sections[I];
    Span := Last^.Along-First^.Along;
    T := (Along-First^.Along)/Span;
    T2 := Sqr(T);
    H00 := 1+T2*(2*T-3);
    H10 := T*(1-T)*(1-T)*Span;
    H01 := T2*(3-2*T);
    H11 := T2*(T-1)*Span;
    for I := 0 to High(Shape) do
      Shape[I] := H00*First^.Shape[I]+H10*First^.Slope[I]+
        H01*Last^.Shape[I]+H11*Last^.Slope[I];
  end;
  Result := (Sqrt(Sqr((Across-Shape[0])/Shape[2])+Sqr((P.Z-Shape[1])/Shape[3])+
    Sqr(Cap))-1)*Min(Shape[2],Shape[3]);
end;

function BlendJoin(A, B, Width: Single): Single;
var
  Overlap: Single;
begin
  Overlap := Max(0,Width-Abs(A-B));
  Result := Min(A,B)-Sqr(Overlap)/(4*Width);
end;


function HasClosedEdges(const Mesh: THandMesh): Boolean;
var
  Edges: TDictionary<UInt64,Integer>;
  Face: THandTriangle;
  Key: UInt64;
  I, A, B, Count: Integer;
begin
  Edges := TDictionary<UInt64,Integer>.Create;
  try
    for Face in Mesh.Triangles do
      for I := 0 to 2 do
      begin
        A := Face[I];
        B := Face[(I+1) mod 3];
        Key := (UInt64(Min(A,B)) shl 32) or UInt64(Max(A,B));
        if not Edges.TryGetValue(Key,Count) then Count := 0;
        if A < B then Inc(Count,11)
        else Inc(Count,9);
        Edges.AddOrSetValue(Key,Count);
      end;
    for Count in Edges.Values do
      if Count <> 20 then Exit(False);
    Result := Length(Mesh.Triangles) > 0;
  finally
    Edges.Free;
  end;
end;

function ExtractHandSurface(const Field: TSurfaceField): THandMesh;
const
  MaxPoint: TVec3 = (X:96;Y:310;Z:40);
  // サーフェスネットで格子面に正負が交互に並ぶ箇所を避けるため、格子の原点をずらす。
  Origins: array[0..5] of TVec3 = (
    (X:-104.3;Y:-160.2;Z:-36.4), (X:-104.7;Y:-160.6;Z:-36.8),
    (X:-104.1;Y:-160.8;Z:-36.6), (X:-104.8;Y:-160.1;Z:-36.3),
    (X:-104.3;Y:-160.2;Z:-36.4), (X:-104.7;Y:-160.6;Z:-36.8));
  Steps: array[0..5] of Single = (2.5,2.5,2.5,2.5,2.2,2.2);
var
  I: Integer;
begin
  for I := Low(Origins) to High(Origins) do
  begin
    Result := ExtractSurface(Field,Origins[I],MaxPoint,Steps[I]);
    if HasClosedEdges(Result) then Exit;
  end;
  // 極端な比率では壊れた面を送出せず、呼び出し元の失敗処理に任せる。
  raise EInvalidOp.Create('Could not build a closed hand surface');
end;

procedure BuildSurfaceDetails(var Hand: THandModel; WristIndex: Integer;
  const Sections: THandFingerSections; const Shape: THandProportions);
const
  // 各指の爪の幅・長さ・角丸。爪の設定や別形状を増やす場合はここから指定する。
  NailStyles: array[THandDigit] of THandNailStyle = (
    (WidthRatio:0.66; LengthRatio:0.34; Roundness:3.0; TipExtensionRatio:0),
    (WidthRatio:0.65; LengthRatio:0.31; Roundness:3.1; TipExtensionRatio:0),
    (WidthRatio:0.67; LengthRatio:0.31; Roundness:3.2; TipExtensionRatio:0),
    (WidthRatio:0.64; LengthRatio:0.31; Roundness:3.1; TipExtensionRatio:0),
    (WidthRatio:0.61; LengthRatio:0.30; Roundness:2.8; TipExtensionRatio:0));
  JointSlope: array[THandDigit] of Single = (-0.16,-0.12,0.07,0.12,0.19);
  // 指の付け根の折れは MCP より指先寄りの、指と掌が分かれる位置に沿わせる。
  BaseCreaseOffset: array[THandDigit] of Single = (4.5,13.0,12.0,12.5,11.0);
var
  Details: TList<THandDetail>;
  Positions: TArray<TVec3>;
  Joint, Next: THandJoint;
  Forward, Across: TVec3;
  I: Integer;
  FingerWidth: Single;
  NailStyle: THandNailStyle;

  procedure AddPalmLine(const A, B, C, D: TVec3; Width, Strength: Single; PalmSide: Boolean = True);
  var
    Origin: TVec3;
    Kind: THandDetailKind;
  begin
    Kind := dkCrease;
    if PalmSide then
    begin
      Kind := dkPalmCrease;
      Strength := Strength*Shape.PalmCreaseStrength;
    end;
    Origin := Hand.Joints[WristIndex].Position;
    Details.Add(CreaseDetail(WristIndex,Subtract(ShapePalmPoint(Shape,A),Origin),
      Subtract(ShapePalmPoint(Shape,B),Origin),Subtract(ShapePalmPoint(Shape,C),Origin),
      Subtract(ShapePalmPoint(Shape,D),Origin),Width,Strength,PalmSide,Kind));
  end;

  procedure AddFingerLine(JointIndex: Integer; HalfLength, Offset, Bend, Width, Strength: Single;
    PalmSide: Boolean);
  var
    Baseline: TVec3;
    Slant: Single;
  begin
    Baseline := Scale(Forward,Offset*DigitLength(Shape,Hand.Joints[JointIndex].Digit));
    Slant := JointSlope[Hand.Joints[JointIndex].Digit]*HalfLength;
    Details.Add(CreaseDetail(JointIndex,
      Add(Baseline,Add(Scale(Across,-HalfLength),Scale(Forward,-Slant))),
      Add(Baseline,Add(Scale(Across,-HalfLength*0.42),Scale(Forward,Bend-Slant*0.4))),
      Add(Baseline,Add(Scale(Across,HalfLength*0.44),Scale(Forward,Bend+Slant*0.4))),
      Add(Baseline,Add(Scale(Across,HalfLength),Scale(Forward,Slant))),
      Width*Shape.FingerWidth,Strength,PalmSide));
  end;

begin
  Details := TList<THandDetail>.Create;
  try
    // 小指側から上がる横ジワ、親指側から伸びる斜め線、母指球を囲む長い弧。
    AddPalmLine(Vec(65,43,0),Vec(39,29,0),Vec(7,44,0),Vec(-15,15,0),1.78,0.76);
    AddPalmLine(Vec(-44,32,0),Vec(-31,21,0),Vec(5,43,0),Vec(32,57,0),1.73,0.67);
    AddPalmLine(Vec(-24,41,0),Vec(9,59,0),Vec(19,91,0),Vec(9,121,0),1.76,0.70);

    // 親指の付け根と手首には、短く薄い折れを添える。
    AddPalmLine(Vec(-45,43,0),Vec(-52,47,0),Vec(-56,61,0),Vec(-54,73,0),1.37,0.39);
    AddPalmLine(Vec(36,127,0),Vec(28,124,0),Vec(17,125,0),Vec(8,129,0),1.53,0.44);
    if Shape.Age <> haInfant then
      AddPalmLine(Vec(-22,129,0),Vec(-18,126,0),Vec(-11,126,0),Vec(-5,128,0),1.35,0.35);
    if Shape.Age = haSenior then
    begin
      AddPalmLine(Vec(-33,29,0),Vec(-24,24,0),Vec(-13,27,0),Vec(-9,33,0),1.13,0.35,False);
      AddPalmLine(Vec(14,33,0),Vec(24,27,0),Vec(36,29,0),Vec(41,36,0),1.16,0.33,False);
      AddPalmLine(Vec(-11,87,0),Vec(-3,82,0),Vec(5,84,0),Vec(15,90,0),1.13,0.28,False);
      AddPalmLine(Vec(35,65,0),Vec(44,62,0),Vec(48,59,0),Vec(53,55,0),1.21,0.30);
      AddPalmLine(Vec(-7,58,0),Vec(-5,48,0),Vec(-3,43,0),Vec(-2,36,0),1.08,0.25,False);
      AddPalmLine(Vec(23,63,0),Vec(21,54,0),Vec(21,49,0),Vec(22,43,0),1.03,0.21,False);
      AddPalmLine(Vec(-34,79,0),Vec(-38,72,0),Vec(-39,68,0),Vec(-39,62,0),1.18,0.31);
    end;
    for I := 0 to High(Hand.Joints)-1 do
    begin
      Joint := Hand.Joints[I];
      if not (Joint.Kind in [hjKnuckle,hjInterphalangeal]) then Continue;
      Next := Hand.Joints[I+1];
      Forward := Subtract(Next.Position,Joint.Position);
      Forward.Z := 0;
      Forward := Normalize(Forward);
      Across := Vec(-Forward.Y,Forward.X,0);
      if Next.Kind = hjTip then
      begin
        NailStyle := NailStyles[Joint.Digit];
        NailStyle.WidthRatio := NailStyle.WidthRatio*(1-0.09*Shape.NailSlenderness);
        NailStyle.LengthRatio := NailStyle.LengthRatio*(1+0.12*Shape.NailSlenderness);
        NailStyle.Roundness := NailStyle.Roundness-0.45*Shape.NailSlenderness;
        NailStyle.TipExtensionRatio := 0.048*Shape.NailSlenderness;
        Details.Add(NailDetail(I,Joint.Position,Next.Position,
          Sections[Joint.Digit][3].HalfWidth,Sections[Joint.Digit][3].HalfDepth,NailStyle));
        FingerWidth := Sections[Joint.Digit][2].HalfWidth;
        AddFingerLine(I,FingerWidth*0.61,0.3,1.55,1.33,0.45,True);
        if Joint.Digit = hdThumb then
          AddFingerLine(I,FingerWidth*0.56,0.0,1.45,1.25,0.32,False);
      end
      else if Joint.Kind = hjInterphalangeal then
      begin
        FingerWidth := Sections[Joint.Digit][1].HalfWidth;
        AddFingerLine(I,FingerWidth*0.74,-0.7,2.15,1.49,0.60,True);
        if Shape.Age > haToddler then
          AddFingerLine(I,FingerWidth*0.53,3.1,1.05,1.17,0.34,True);
        if Shape.Age = haSenior then
          AddFingerLine(I,FingerWidth*0.48,3.8,1.3,1.13,0.40,False);
        AddFingerLine(I,FingerWidth*0.60,0.4,1.35,1.31,0.34,False);
      end
      else
      begin
        FingerWidth := Sections[Joint.Digit][0].HalfWidth;
        if Joint.Digit = hdThumb then FingerWidth := Sections[hdThumb][1].HalfWidth;
        AddFingerLine(I,FingerWidth*0.69,BaseCreaseOffset[Joint.Digit],-1.65,1.47,0.48,True);
      end;
    end;
    Hand.Details := Details.ToArray;
  finally
    Details.Free;
  end;
  SetLength(Positions,Length(Hand.Joints));
  for I := 0 to High(Positions) do Positions[I] := Hand.Joints[I].Position;
  Hand.Skin := RefineHandSurface(Hand.Skin,Hand.Details,Positions,Hand.NailSamples);
end;

procedure THandModel.MirrorX;
var
  I: Integer;
begin
  Skin.MirrorX;
  for I := 0 to High(Joints) do Joints[I].Position.X := -Joints[I].Position.X;
  for I := 0 to High(Details) do Details[I].MirrorX;
  for I := 0 to High(NailSamples) do NailSamples[I].RestPosition.X := -NailSamples[I].RestPosition.X;
end;

procedure THandModel.SetNailGrowth(Growth: Single);
begin
  // 他のオブジェクトやプレビューと共有している基準の頂点を保持する。
  Skin.Vertices := Copy(Skin.Vertices);
  ApplyNailGrowth(Skin,Details,NailSamples,EnsureRange(Growth,0.0,1.0));
end;

function ArmLengthScale(LengthPercent: Single): Single;
begin
  // 0 では前腕を手首の切り口へ縮め、閉じた面と法線を保てる厚みだけ残す。
  Result := EnsureRange(LengthPercent/DefaultArmLength,0.0035,2.0);
end;

function HandArmSpanDelta(LengthPercent: Single): Single;
begin
  Result := ForearmSurfaceLength*(ArmLengthScale(LengthPercent)-1);
end;

function HandArmAnchorHeight(LengthPercent: Single): Single;
begin
  // 回転の原点を手側に保つため、前腕を伸ばした分だけ上下対称に範囲を確保する。
  Result := HandAnchorHeight+2*Max(0,HandArmSpanDelta(LengthPercent));
end;

procedure THandModel.SetArmLength(LengthPercent: Single);
var
  WristPoint, P, N: TVec3;
  V: ^THandVertex;
  LongitudinalScale, WidthChange, DepthChange, Along, Ease, Slope, Width, Depth: Single;
  I: Integer;
begin
  if LengthPercent = DefaultArmLength then Exit;
  LongitudinalScale := ArmLengthScale(LengthPercent);
  if LongitudinalScale < 1 then
  begin
    WidthChange := 0.23*(LongitudinalScale-1);
    DepthChange := 0.42*(LongitudinalScale-1);
  end
  else
  begin
    WidthChange := 0.16*(LongitudinalScale-1);
    DepthChange := 0.14*(LongitudinalScale-1);
  end;

  // 共有している基準頂点と関節を保持し、手首より先の手の形は固定する。
  Skin.Vertices := Copy(Skin.Vertices);
  Joints := Copy(Joints);
  WristPoint := Joints[1].Position;
  for I := 0 to High(Skin.Vertices) do
  begin
    V := @Skin.Vertices[I];
    P := Subtract(V^.Position,WristPoint);
    if P.Y <= 0 then Continue;
    Along := Min(1,P.Y/ForearmSurfaceLength);
    Ease := Along*Along*(3-2*Along);
    Width := 1+WidthChange*Ease;
    Depth := 1+DepthChange*Ease;
    // 手首に滑らかにつなぎ、肘側へ向かう太さの変化を法線にも反映する。
    Slope := 6*Along*(1-Along)/ForearmSurfaceLength;
    N := V^.Normal;
    N.X := N.X/Width;
    N.Z := N.Z/Depth;
    N.Y := (N.Y-Slope*(N.X*P.X*WidthChange+N.Z*P.Z*DepthChange))/LongitudinalScale;
    V^.Normal := Normalize(N);
    V^.Position := Add(WristPoint,Vec(P.X*Width,P.Y*LongitudinalScale,P.Z*Depth));
  end;

  P := Subtract(Joints[0].Position,WristPoint);
  Along := P.Y/ForearmSurfaceLength;
  Ease := Along*Along*(3-2*Along);
  Joints[0].Position := Add(WristPoint,
    Vec(P.X*(1+WidthChange*Ease),P.Y*LongitudinalScale,P.Z*(1+DepthChange*Ease)));
end;

function BuildHandModel(Mirror: Boolean): THandModel;
begin
  Result := BuildHandModel(HandProportions(haAdult,hsMale),Mirror);
end;

function BuildHandModel(const Shape: THandProportions; Mirror: Boolean): THandModel;
var
  Palm, Pad: TLoft;
  Fingers: array[THandDigit] of TLoft;
  Digit: THandDigit;
  Joints: TArray<THandJoint>;
  Count, I, Parent, WristIndex: Integer;
  ShapedFinger: THandFingerSections;
  ShapedPalm: array[Low(PalmSections)..High(PalmSections)] of TSection;
  ShapedPad: array[Low(ThumbPad)..High(ThumbPad)] of TSection;
  LoftSections: TArray<TSection>;
  TipCap, LengthFactor: Single;
  Distances: THandDigitWeights;
  P: TVec3;
  PalmDistance, Nearest, Total: Single;

  function AddJoint(AParent: Integer; ADigit: THandDigit; Kind: THandJointKind;
    const Position: TVec3): Integer;
  begin
    Result := Count;
    Joints[Count].Parent := AParent;
    Joints[Count].Digit := ADigit;
    Joints[Count].Kind := Kind;
    Joints[Count].Position := Position;
    Inc(Count);
  end;

begin
  for I := Low(ShapedPalm) to High(ShapedPalm) do
    ShapedPalm[I] := ShapePalmSection(Shape,PalmSections[I]);
  for I := Low(ShapedPad) to High(ShapedPad) do
    ShapedPad[I] := ShapePalmSection(Shape,ThumbPad[I]);
  Palm := MakeLoft(ShapedPalm,7,23);
  Pad := MakeLoft(ShapedPad,11,14);
  Result.GripRoom := Shape.GripRoom;
  SetLength(Joints,2+4+4*5);
  Count := 0;
  Parent := AddJoint(-1,hdThumb,hjForearmEnd,ShapePalmPoint(Shape,ForearmEnd));
  WristIndex := AddJoint(Parent,hdThumb,hjWrist,ShapePalmPoint(Shape,Wrist));
  for Digit := Low(THandDigit) to High(THandDigit) do
  begin
    ShapeFinger(Shape,Digit,ShapedFinger[Digit]);
    LengthFactor := DigitLength(Shape,Digit);
    TipCap := FingerTipCaps[Digit]*LengthFactor*(1+0.16*Shape.Roundness);
    if Shape.KnuckleRelief <> 0 then
    begin
      // 関節間にも断面を置き、同じ骨階層のまま節の凹凸を変える。
      SetLength(LoftSections,7);
      for I := 0 to 3 do LoftSections[2*I] := ShapedFinger[Digit][I];
      for I := 0 to 2 do
      begin
        LoftSections[2*I+1].Center := Scale(Add(LoftSections[2*I].Center,LoftSections[2*I+2].Center),0.5);
        LoftSections[2*I+1].HalfWidth := (LoftSections[2*I].HalfWidth+LoftSections[2*I+2].HalfWidth)*
          0.5*(1-Shape.KnuckleRelief);
        LoftSections[2*I+1].HalfDepth := (LoftSections[2*I].HalfDepth+LoftSections[2*I+2].HalfDepth)*
          0.5*(1-0.55*Shape.KnuckleRelief);
      end;
      Fingers[Digit] := MakeLoft(LoftSections,FingerBaseCaps[Digit]*LengthFactor,TipCap);
    end
    else
      Fingers[Digit] := MakeLoft(ShapedFinger[Digit],FingerBaseCaps[Digit]*LengthFactor,TipCap);
    if Digit = hdThumb then
      Parent := AddJoint(WristIndex,Digit,hjMetacarpalBase,ShapedFinger[Digit][0].Center)
    else
    begin
      Parent := AddJoint(WristIndex,Digit,hjMetacarpalBase,ShapePalmPoint(Shape,MetacarpalBases[Digit]));
      Parent := AddJoint(Parent,Digit,hjKnuckle,ShapedFinger[Digit][0].Center);
    end;
    if Digit = hdThumb then
      Parent := AddJoint(Parent,Digit,hjKnuckle,ShapedFinger[Digit][1].Center)
    else
      Parent := AddJoint(Parent,Digit,hjInterphalangeal,ShapedFinger[Digit][1].Center);
    Parent := AddJoint(Parent,Digit,hjInterphalangeal,ShapedFinger[Digit][2].Center);
    AddJoint(Parent,Digit,hjTip,Add(ShapedFinger[Digit][3].Center,
      Scale(Fingers[Digit].Axis,TipCap*0.60)));
  end;
  Result.Joints := Joints;
  Result.Skin := ExtractHandSurface(
    function(const P: TVec3): Single
    var
      Finger: THandDigit;
      Width: Single;
    begin
      Result := BlendJoin(LoftField(Palm,P),LoftField(Pad,P),5);
      Result := BlendJoin(Result,LoftField(Fingers[hdThumb],P),7);
      for Finger := hdIndex to hdLittle do
      begin
        // 指の間に水かきを残し、付け根を過ぎた指は個別の輪郭を保つ。
        Width := 2+7*EnsureRange((P.Y+52)/48,0.0,1.0);
        Result := BlendJoin(Result,LoftField(Fingers[Finger],P),Width);
      end;
    end);
  BuildSurfaceDetails(Result,WristIndex,ShapedFinger,Shape);

  SetLength(Result.DigitWeights,Length(Result.Skin.Vertices));
  for I := 0 to High(Result.Skin.Vertices) do
  begin
    P := Result.Skin.Vertices[I].Position;
    if P.Y > 113 then Continue;
    PalmDistance := Min(LoftField(Palm,P),LoftField(Pad,P));
    Nearest := PalmDistance;
    for Digit := Low(THandDigit) to High(THandDigit) do
    begin
      Distances[Digit] := LoftField(Fingers[Digit],P);
      Nearest := Min(Nearest,Distances[Digit]);
    end;

    // 接続部では隣接する指と掌の影響を残し、離れた指の動きは伝えない。
    Total := Sqr(Max(0,1-(PalmDistance-Nearest)/9));
    for Digit := Low(THandDigit) to High(THandDigit) do
    begin
      Distances[Digit] := Sqr(Max(0,1-(Distances[Digit]-Nearest)/9));
      Total := Total+Distances[Digit];
    end;
    for Digit := Low(THandDigit) to High(THandDigit) do
      Result.DigitWeights[I][Digit] := Distances[Digit]/Total;
  end;
  if Mirror then Result.MirrorX;
end;

end.
