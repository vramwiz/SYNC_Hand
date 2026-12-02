unit Hand_Model;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 片手の基準姿勢、関節階層、前腕から指先までつながる皮膚メッシュを組み立てる。

interface

uses
  Hand_Mesh, Hand_Details;

type
  THandDigit = (hdThumb, hdIndex, hdMiddle, hdRing, hdLittle);
  THandJointKind = (hjForearmEnd, hjWrist, hjMetacarpalBase, hjKnuckle, hjInterphalangeal, hjTip);
  THandJoint = record
    Parent: Integer;  // 前腕の端（根）だけ -1。ほかは配列内の親のインデックス。
    Digit: THandDigit;  // 前腕と手首を除く。
    Kind: THandJointKind;
    Position: TVec3;  // バインド姿勢のモデル座標。
  end;
  THandModel = record
    Skin: THandMesh;
    Joints: TArray<THandJoint>;
    Details: TArray<THandDetail>;
    procedure MirrorX;
  end;

const
  HandAnchorWidth = 204;
  HandAnchorHeight = 604;

// DLL 初期化時に右手を生成する。Mirror は同じモデルと関節を左右反転する。
function BuildHandModel(Mirror: Boolean = False): THandModel;

implementation

uses
  System.Math, System.Generics.Collections;

type
  TSection = record
    Center: TVec3;
    HalfWidth, HalfDepth: Single;
  end;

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
  FingerBaseCaps: array[THandDigit] of Single = (15,20,23,20,20);
  FingerTipCaps: array[THandDigit] of Single = (10,10,11,10,9);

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


procedure BuildSurfaceDetails(var Hand: THandModel; WristIndex: Integer);
const
  // 各指の爪の幅・長さ・角丸。爪の設定や別形状を増やす場合はここから指定する。
  NailStyles: array[THandDigit] of THandNailStyle = (
    (WidthRatio:0.66; LengthRatio:0.34; Roundness:3.0),
    (WidthRatio:0.65; LengthRatio:0.31; Roundness:3.1),
    (WidthRatio:0.67; LengthRatio:0.31; Roundness:3.2),
    (WidthRatio:0.64; LengthRatio:0.31; Roundness:3.1),
    (WidthRatio:0.61; LengthRatio:0.30; Roundness:2.8));
var
  Details: TList<THandDetail>;
  Positions: TArray<TVec3>;
  Joint, Next: THandJoint;
  Forward, Across: TVec3;
  I: Integer;
  FingerWidth: Single;

  procedure AddPalmLine(const A, B, C, D: TVec3; Width, Strength: Single);
  var
    Origin: TVec3;
  begin
    Origin := Hand.Joints[WristIndex].Position;
    Details.Add(CreaseDetail(WristIndex,Subtract(A,Origin),Subtract(B,Origin),
      Subtract(C,Origin),Subtract(D,Origin),Width,Strength,True));
  end;

  procedure AddFingerLine(JointIndex: Integer; Length, Bend, Width, Strength: Single;
    PalmSide: Boolean);
  begin
    Details.Add(CreaseDetail(JointIndex,Scale(Across,-Length),
      Add(Scale(Across,-Length*0.40),Scale(Forward,Bend)),
      Add(Scale(Across,Length*0.45),Scale(Forward,Bend*0.85)),
      Scale(Across,Length),Width,Strength,PalmSide));
  end;

begin
  Details := TList<THandDetail>.Create;
  try
    // 母指球の弧、掌中央の斜め線、指の付け根寄りの短い横線。
    AddPalmLine(Vec(-30,14,0),Vec(-40,37,0),Vec(-31,77,0),Vec(-10,103,0),2.05,0.78);
    AddPalmLine(Vec(-29,18,0),Vec(-14,26,0),Vec(23,53,0),Vec(51,45,0),1.82,0.66);
    AddPalmLine(Vec(57,18,0),Vec(39,8,0),Vec(19,8,0),Vec(3,15,0),1.76,0.62);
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
        Details.Add(NailDetail(I,Joint.Position,Next.Position,
          FingerSections[Joint.Digit,3].HalfWidth,NailStyles[Joint.Digit]));
        FingerWidth := FingerSections[Joint.Digit,2].HalfWidth;
        AddFingerLine(I,FingerWidth*0.55,1.3,1.45,0.43,True);
        if Joint.Digit = hdThumb then
          AddFingerLine(I,FingerWidth*0.58,1.25,1.40,0.28,False);
      end
      else if Joint.Kind = hjInterphalangeal then
      begin
        FingerWidth := FingerSections[Joint.Digit,1].HalfWidth;
        AddFingerLine(I,FingerWidth*0.69,1.5,1.65,0.60,True);
        AddFingerLine(I,FingerWidth*0.62,1.2,1.42,0.36,False);
      end
      else
      begin
        FingerWidth := FingerSections[Joint.Digit,0].HalfWidth;
        AddFingerLine(I,FingerWidth*0.61,1.65,1.55,0.48,True);
      end;
    end;
    Hand.Details := Details.ToArray;
  finally
    Details.Free;
  end;
  SetLength(Positions,Length(Hand.Joints));
  for I := 0 to High(Positions) do Positions[I] := Hand.Joints[I].Position;
  Hand.Skin := RefineHandSurface(Hand.Skin,Hand.Details,Positions);
end;

procedure THandModel.MirrorX;
var
  I: Integer;
begin
  Skin.MirrorX;
  for I := 0 to High(Joints) do Joints[I].Position.X := -Joints[I].Position.X;
  for I := 0 to High(Details) do Details[I].MirrorX;
end;

function BuildHandModel(Mirror: Boolean): THandModel;
var
  Palm, Pad: TLoft;
  Fingers: array[THandDigit] of TLoft;
  Digit: THandDigit;
  Joints: TArray<THandJoint>;
  Count, I, Parent, WristIndex: Integer;
  Sections: array[0..3] of TSection;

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
  Palm := MakeLoft(PalmSections,7,23);
  Pad := MakeLoft(ThumbPad,11,14);
  SetLength(Joints,2+4+4*5);
  Count := 0;
  Parent := AddJoint(-1,hdThumb,hjForearmEnd,ForearmEnd);
  WristIndex := AddJoint(Parent,hdThumb,hjWrist,Wrist);
  for Digit := Low(THandDigit) to High(THandDigit) do
  begin
    for I := 0 to 3 do Sections[I] := FingerSections[Digit,I];
    Fingers[Digit] := MakeLoft(Sections,FingerBaseCaps[Digit],FingerTipCaps[Digit]);
    if Digit = hdThumb then
      Parent := AddJoint(WristIndex,Digit,hjMetacarpalBase,Sections[0].Center)
    else
    begin
      Parent := AddJoint(WristIndex,Digit,hjMetacarpalBase,MetacarpalBases[Digit]);
      Parent := AddJoint(Parent,Digit,hjKnuckle,Sections[0].Center);
    end;
    if Digit = hdThumb then
      Parent := AddJoint(Parent,Digit,hjKnuckle,Sections[1].Center)
    else
      Parent := AddJoint(Parent,Digit,hjInterphalangeal,Sections[1].Center);
    Parent := AddJoint(Parent,Digit,hjInterphalangeal,Sections[2].Center);
    AddJoint(Parent,Digit,hjTip,Add(Sections[3].Center,
      Scale(Fingers[Digit].Axis,FingerTipCaps[Digit]*0.60)));
  end;
  Result.Joints := Joints;
  Result.Skin := ExtractSurface(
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
    end,
    Vec(-104.3,-160.2,-36.4),Vec(96,310,40),2.5);
  BuildSurfaceDetails(Result,WristIndex);
  if Mirror then Result.MirrorX;
end;

end.
