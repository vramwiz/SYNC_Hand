unit Hand_ModelTests;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 生成した手の連結性、関節階層、各形状と編集ポーズを検査する。

interface

uses Hand_Model;

type
  THandVariantSkinCounts = array[THandAge,THandSex] of Integer;

// 各モデルの三角形を検査し、描画で送出される頂点数をホスト検査へ返す。
procedure CheckModels(out SkinCount: Integer; out VariantCounts: THandVariantSkinCounts);
procedure Check(Condition: Boolean; const MessageText: string);

implementation

uses
  System.SysUtils, System.Math, System.Generics.Collections,
  Hand_Mesh, Hand_Details, Hand_Pose;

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
procedure CheckPoseModel(const Hand: THandModel; Pose: THandPose);
const
  Extended: array[hpFist..hpLittle] of set of THandDigit = (
    [], [hdIndex,hdMiddle], [hdThumb..hdLittle], [hdIndex], [hdIndex..hdRing],
    [hdIndex..hdLittle], [hdThumb], [hdMiddle], [hdRing], [hdLittle]);
var
  Posed: TPosedHand;
  Tips, RestTips, Knuckles: array[THandDigit] of TVec3;
  A, B: TVec3;
  Opening: Single;
  I, Parent: Integer;
  V, Rest: THandVertex;
  Digit: THandDigit;
  MovedNail: Boolean;
begin
  Posed := BuildHandPose(Hand,Pose);
  Check((Length(Posed.Skin.Vertices) = Length(Hand.Skin.Vertices)) and
    (Length(Posed.Skin.Triangles) = Length(Hand.Skin.Triangles)) and
    CompareMem(@Posed.Skin.Triangles[0],@Hand.Skin.Triangles[0],
      Length(Hand.Skin.Triangles)*SizeOf(THandTriangle)),'Pose uses the original topology');
  MovedNail := False;
  for I := 0 to High(Hand.Skin.Vertices) do
  begin
    Rest := Hand.Skin.Vertices[I];
    V := Posed.Skin.Vertices[I];
    Check((V.Nail = Rest.Nail) and (V.NailTip = Rest.NailTip) and
      (V.NailGlint = Rest.NailGlint) and (V.Crease = Rest.Crease) and (V.PalmCrease = Rest.PalmCrease) and
      (V.PalmTone = Rest.PalmTone),'Surface details follow the skin');
    Check(InRange(Dot(V.Normal,V.Normal),0.99,1.01),'Pose normals remain unit vectors');
    A := Subtract(V.Position,Rest.Position);
    if (V.Nail > 0.9) and (Dot(A,A) > 16) then MovedNail := True;
    if Rest.Position.Y >= Hand.Joints[1].Position.Y then
      Check(CompareMem(@Rest,@V,SizeOf(THandVertex)),'Forearm positions and normals stay fixed');
  end;
  Check(MovedNail,'Nails move with the fingers');

  for I := 0 to High(Hand.Joints) do
  begin
    if Hand.Joints[I].Kind in [hjForearmEnd,hjWrist] then
      Check(CompareMem(@Hand.Joints[I].Position,@Posed.Joints[I].Position,SizeOf(TVec3)),
        'Forearm and wrist joints stay fixed');
    Parent := Hand.Joints[I].Parent;
    if Parent < 0 then Continue;
    A := Subtract(Hand.Joints[I].Position,Hand.Joints[Parent].Position);
    B := Subtract(Posed.Joints[I].Position,Posed.Joints[Parent].Position);
    Check(Abs(Sqrt(Dot(A,A))-Sqrt(Dot(B,B))) < 0.001,'Bone lengths are preserved');
    Digit := Hand.Joints[I].Digit;
    if Hand.Joints[I].Kind = hjKnuckle then Knuckles[Digit] := Posed.Joints[I].Position;
    if Hand.Joints[I].Kind <> hjTip then Continue;
    Tips[Digit] := Posed.Joints[I].Position;
    RestTips[Digit] := Hand.Joints[I].Position;
    if Digit = hdThumb then Continue;
    if Digit in Extended[Pose] then
      Check(Tips[Digit].Y < RestTips[Digit].Y+20,'Selected fingertip stays extended')
    else
      Check((Tips[Digit].Y-RestTips[Digit].Y > 75) and
        InRange(Tips[Digit].Z,5,61),'Selected fingertip curls toward the palm');
  end;
  case Pose of
    hpScissors:
      begin
        A := Subtract(Tips[hdIndex],Knuckles[hdIndex]);
        B := Subtract(Tips[hdMiddle],Knuckles[hdMiddle]);
        Opening := RadToDeg(ArcTan2(Abs(A.X*B.Y-A.Y*B.X),A.X*B.X+A.Y*B.Y));
        Check(InRange(Opening,20.0,25.0),'Scissors has a narrow V');
        Check((Tips[hdThumb].Z > Tips[hdRing].Z+10) and
          (Abs(Tips[hdThumb].X-Tips[hdRing].X) < 20),'Thumb rests in front of the folded ring finger');
      end;
    hpFist:
      Check((Tips[hdThumb].X > Tips[hdMiddle].X+4) and
        (Tips[hdThumb].Z > Tips[hdMiddle].Z+24),'Thumb crosses in front of the fingers');
    hpPaper:
      Check(Tips[hdLittle].X-Tips[hdThumb].X >
        RestTips[hdLittle].X-RestTips[hdThumb].X+8,'Paper spreads wider than the basic pose');
    hpThumbUp:
      Check(Tips[hdThumb].Y < Tips[hdIndex].Y-20,'Thumb is raised above the folded fingers');
    hpFour:
      Check((Tips[hdThumb].X > -15) and (Tips[hdThumb].Y > 0),'Thumb tucks across the palm');
  end;
end;

procedure CheckModel(out ExpectedSkinCount: Integer);
var
  Hand, Mirrored: THandModel;
  Pose: THandPose;
  EdgeUse: TDictionary<UInt64,Integer>;
  Tri: THandTriangle;
  Joint: THandJoint;
  BaseCreaseCounts, NailCounts, TipCounts, KnuckleCounts, IPCounts: array[THandDigit] of Integer;
  I, J, A, B, Total, FacesAgainstNormal: Integer;
  Key: UInt64;
  Sign: Integer;
  Edge, Edge2, N, Forward: TVec3;
  MinY, MaxY, Offset: Single;
  Parents: TArray<Integer>;
  Digit: THandDigit;
  Detail: THandDetail;
  Vertex: THandVertex;
  VisibleNail, VisiblePalmCrease, VisibleBackCrease, VisibleWristCrease: Boolean;

  function Root(Index: Integer): Integer;
  begin
    Result := Index;
    while Parents[Result] <> Result do Result := Parents[Result];
  end;

begin
  Hand := BuildHandModel;
  Check(Length(Hand.Skin.Triangles) > 5000,'Detailed hand surface');
  CheckThumbSilhouette(Hand.Skin);
  for Pose := hpFist to High(THandPose) do CheckPoseModel(Hand,Pose);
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

  FillChar(BaseCreaseCounts,SizeOf(BaseCreaseCounts),0);
  FillChar(NailCounts,SizeOf(NailCounts),0);
  for Detail in Hand.Details do
  begin
    Check(InRange(Detail.Joint,0,High(Hand.Joints)),'Surface detail has a bind joint');
    Joint := Hand.Joints[Detail.Joint];
    if Detail.Kind <> dkNail then
    begin
      if Detail.PalmSide and (Joint.Kind = hjKnuckle) then
      begin
        Forward := Subtract(Hand.Joints[Detail.Joint+1].Position,Joint.Position);
        Forward.Z := 0;
        Offset := Dot(Scale(Add(Detail.Points[0],Detail.Points[3]),0.5),Normalize(Forward));
        if Joint.Digit = hdThumb then Check(InRange(Offset,3.0,6.0),'Thumb fold at its base')
        else Check(InRange(Offset,10.0,15.0),'Finger fold at the palm junction');
        Inc(BaseCreaseCounts[Joint.Digit]);
      end;
      Continue;
    end;
    Check((Joint.Kind = hjInterphalangeal) and
      (Hand.Joints[Detail.Joint+1].Kind = hjTip),'Nail binds to distal phalanx');
    Inc(NailCounts[Joint.Digit]);
  end;
  for Digit := Low(THandDigit) to High(THandDigit) do
  begin
    Check(NailCounts[Digit] = 1,'Each digit has one nail');
    Check(BaseCreaseCounts[Digit] = 1,'Each digit has one base crease');
  end;
  VisibleNail := False;
  VisiblePalmCrease := False;
  VisibleBackCrease := False;
  VisibleWristCrease := False;
  for Vertex in Hand.Skin.Vertices do
  begin
    if Vertex.Nail > 0.9 then VisibleNail := True;
    if (Vertex.PalmCrease > 0.04) and (Vertex.Normal.Z > 0.5) then VisiblePalmCrease := True;
    if (Vertex.Crease > 0.25) and (Vertex.Normal.Z < -0.5) then VisibleBackCrease := True;
    if (Vertex.PalmCrease > 0.02) and (Vertex.Normal.Z > 0.5) and
      InRange(Vertex.Position.Y,123,132) then VisibleWristCrease := True;
    Check((Vertex.Nail <= 0) or (Vertex.Normal.Z < -0.17),'Nails stay on the back of the fingers');
  end;
  Check(VisibleNail and VisiblePalmCrease and VisibleBackCrease,'Visible nail and crease detail');
  Check(VisibleWristCrease,'Subtle crease on the palm side of the wrist');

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

procedure CheckAppearanceModels(out VariantSkinCount: THandVariantSkinCounts);
var
  Age: THandAge;
  Sex: THandSex;
  Hand, Shorter: THandModel;
  Shape: THandProportions;
  Joint: THandJoint;
  Vertex: THandVertex;
  PalmCoverage: Single;
  Context: string;
  Edges: TDictionary<UInt64,Integer>;
  Face: THandTriangle;
  I, A, B, Count: Integer;
  Edge: UInt64;
begin
  for Sex := Low(THandSex) to High(THandSex) do
    for Age := Low(THandAge) to High(THandAge) do
    begin
      Shape := HandProportions(Age,Sex);
      Context := Format(' age=%d sex=%d',[Ord(Age),Ord(Sex)]);
      Hand := BuildHandModel(Shape);
      Check((Length(Hand.Skin.Triangles) > 10000) and (Length(Hand.Joints) = 26),
        'Complete variant mesh'+Context);
      VariantSkinCount[Age,Sex] := Length(Hand.Skin.Triangles)*3;
      PalmCoverage := 0;
      for Vertex in Hand.Skin.Vertices do
        PalmCoverage := Max(PalmCoverage,Vertex.PalmCrease);
      if Age = haSenior then Check(PalmCoverage > 0.5,'Visible senior palm creases'+Context)
      else Check(InRange(PalmCoverage,0.009,0.06),'Faint palm creases'+Context);
      for Joint in Hand.Joints do
        Check(InsideMesh(Hand.Skin,Joint.Position),'Variant joint inside skin'+Context);
      Edges := TDictionary<UInt64,Integer>.Create;
      try
        for Face in Hand.Skin.Triangles do
          for I := 0 to 2 do
          begin
            A := Face[I];
            B := Face[(I+1) mod 3];
            Edge := (UInt64(Min(A,B)) shl 32) or UInt64(Max(A,B));
            if not Edges.TryGetValue(Edge,Count) then Count := 0;
            if A < B then Inc(Count,11)
            else Inc(Count,9);
            Edges.AddOrSetValue(Edge,Count);
          end;
        for Count in Edges.Values do Check(Count = 20,'Sealed variant surface'+Context);
        Check(Length(Hand.Skin.Vertices)-Edges.Count+Length(Hand.Skin.Triangles) = 2,
          'Variant surface stays connected and has no tunnels'+Context);
      finally
        Edges.Free;
      end;
      Writeln(Format('Appearance %d/%d: %d triangles',[Ord(Age),Ord(Sex),Length(Hand.Skin.Triangles)]));
    end;

  Shape := HandProportions(haAdult,hsMale);
  Hand := BuildHandModel(Shape);
  Shape.FingerLength := 0.85;
  Shorter := BuildHandModel(Shape);
  Check((Shorter.Joints[15].Position.Y > Hand.Joints[15].Position.Y+14) and
    CompareMem(@Shorter.Joints[1].Position,@Hand.Joints[1].Position,SizeOf(TVec3)),
    'Finger length factor retargets the bones independently of the wrist');
end;

procedure CheckNailGrowth;
var
  Sex: THandSex;
  Hand, Medium, Long, Mirrored: THandModel;
  Sample: THandNailSample;
  Detail: THandDetail;
  I: Integer;
  Digit: THandDigit;
  Along: Single;
  BaseTip, MediumTip, LongTip: array[THandDigit] of Single;
begin
  for Sex := Low(THandSex) to High(THandSex) do
  begin
    Hand := BuildHandModel(HandProportions(haAdult,Sex));
    Medium := Hand;
    Long := Hand;
    Medium.SetNailGrowth(0.5);
    Long.SetNailGrowth(1);
    Check(CompareMem(@Hand.Joints[0],@Long.Joints[0],Length(Hand.Joints)*SizeOf(THandJoint)),
      'Nail length leaves the finger skeleton in place');
    Check(Length(Long.Skin.Triangles) = Length(Hand.Skin.Triangles),'Nail length reuses the mesh topology');
    for Digit := Low(THandDigit) to High(THandDigit) do
    begin
      BaseTip[Digit] := -MaxSingle;
      MediumTip[Digit] := -MaxSingle;
      LongTip[Digit] := -MaxSingle;
    end;
    for Sample in Hand.NailSamples do
    begin
      Detail := Hand.Details[Sample.Detail];
      Digit := Hand.Joints[Detail.Joint].Digit;
      I := Sample.Vertex;
      Along := Sample.Along;
      if Hand.Skin.Vertices[I].Nail > 0.55 then BaseTip[Digit] := Max(BaseTip[Digit],
        Along+Dot(Subtract(Hand.Skin.Vertices[I].Position,Sample.RestPosition),Detail.Axis));
      if Medium.Skin.Vertices[I].Nail > 0.55 then MediumTip[Digit] := Max(MediumTip[Digit],
        Along+Dot(Subtract(Medium.Skin.Vertices[I].Position,Sample.RestPosition),Detail.Axis));
      if Long.Skin.Vertices[I].Nail > 0.55 then LongTip[Digit] := Max(LongTip[Digit],
        Along+Dot(Subtract(Long.Skin.Vertices[I].Position,Sample.RestPosition),Detail.Axis));
    end;
    for Digit := Low(THandDigit) to High(THandDigit) do
      Check((MediumTip[Digit] > BaseTip[Digit]+0.15) and (LongTip[Digit] > MediumTip[Digit]+0.15) and
        (LongTip[Digit] > BaseTip[Digit]+2),
        'Every nail grows through the full control range');
    Long.SetNailGrowth(0);
    Check(CompareMem(@Hand.Skin.Vertices[0],@Long.Skin.Vertices[0],
      Length(Hand.Skin.Vertices)*SizeOf(THandVertex)),'Nail growth resets exactly to the sex-specific default');

    Mirrored := BuildHandModel(HandProportions(haAdult,Sex),True);
    Mirrored.SetNailGrowth(1);
    Long.SetNailGrowth(1);
    for I := 0 to High(Long.Skin.Vertices) do
      Check(((Mirrored.Skin.Vertices[I].Position.X+Long.Skin.Vertices[I].Position.X) = 0) and
        (Mirrored.Skin.Vertices[I].Position.Y = Long.Skin.Vertices[I].Position.Y) and
        (Mirrored.Skin.Vertices[I].Position.Z = Long.Skin.Vertices[I].Position.Z),
        'Extended nails mirror with the base surface');
    if Sex = hsMale then CheckPoseModel(Long,hpScissors);
  end;
  Writeln('Nail length: PASS');
end;

procedure CheckArmLength;
var
  Model, Short, Extended: THandModel;
  I: Integer;
  WristY, MaxY, ShortY, LongY, WristWidth, ElbowWidth: Single;
  V, W: THandVertex;
begin
  Model := BuildHandModel;
  Short := Model;
  Extended := Model;
  Short.SetArmLength(0);
  Extended.SetArmLength(100);
  WristY := Model.Joints[1].Position.Y;
  MaxY := WristY;
  ShortY := WristY;
  LongY := WristY;
  WristWidth := 0;
  ElbowWidth := 0;
  for I := 0 to High(Model.Skin.Vertices) do
  begin
    V := Model.Skin.Vertices[I];
    W := Extended.Skin.Vertices[I];
    if V.Position.Y <= WristY then
    begin
      Check(CompareMem(@V,@W,SizeOf(V)) and
        CompareMem(@V,@Short.Skin.Vertices[I],SizeOf(V)),'Arm length preserves the hand');
      if V.Position.Y >= WristY-8 then
        WristWidth := Max(WristWidth,Abs(V.Position.X-Model.Joints[1].Position.X));
      Continue;
    end;
    MaxY := Max(MaxY,V.Position.Y);
    ShortY := Max(ShortY,Short.Skin.Vertices[I].Position.Y);
    LongY := Max(LongY,W.Position.Y);
    if V.Position.Y >= 265 then
      ElbowWidth := Max(ElbowWidth,Abs(W.Position.X-Model.Joints[1].Position.X));
    Check(SameValue(Dot(W.Normal,W.Normal),1,1E-4) and
      SameValue(Dot(Short.Skin.Vertices[I].Normal,Short.Skin.Vertices[I].Normal),1,1E-4),
      'Arm normals remain usable at both limits');
  end;
  Check((MaxY > 290) and (ShortY < WristY+1) and (LongY < HandArmAnchorHeight(100)*0.5) and
    SameValue(LongY-WristY,2*(MaxY-WristY),1E-3),'Arm length and anchor at both limits');
  Check(ElbowWidth > WristWidth+9,'Forearm tapers from the elbow to the wrist');
  Check((Short.Joints[0].Position.Y < WristY+1) and
    SameValue(Extended.Joints[0].Position.Y-WristY,2*(Model.Joints[0].Position.Y-WristY),1E-3),
    'Forearm root follows the adjusted length');
  for I := 1 to High(Model.Joints) do
    Check(CompareMem(@Model.Joints[I],@Short.Joints[I],SizeOf(THandJoint)) and
      CompareMem(@Model.Joints[I],@Extended.Joints[I],SizeOf(THandJoint)),
      'Wrist and finger joints remain fixed');
end;

procedure CheckEditablePoses;
var
  Shape: THandProportions;
  Model: THandModel;
  P, Decoded, Empty: THandPosePair;
  OpenHand, Bent, HalfPose, Stock: TPosedHand;
  I, Base: Integer;
  PriorLength, NewLength: Single;
  Text: string;
  Pose: THandPose;
begin
  Shape := HandProportions(haToddler,hsFemale);
  Model := BuildHandModel(Shape);
  P.BeforePose := PresetPose(hpOpen);
  P.AfterPose := PresetPose(hpOpen);
  P.AfterPose.Angles[hdIndex,0] := ClampJointAngle(hpOpen,hdIndex,0,330,-110);
  P.AfterPose.Angles[hdIndex,1] := ClampJointAngle(hpOpen,hdIndex,1,410,0);
  Text := EncodeHandPoses(P);
  Check(DecodeHandPoses(Text,Decoded) and CompareMem(@P,@Decoded,SizeOf(P)),'Independent endpoint round trip');
  Check(not IsLegacyHandPoses(Text) and DecodeHandPoses('V1:'+Copy(Text,4,Length(Text)),Empty),
    'Legacy edited poses can still be decoded');
  Check(not DecodeHandPoses('V3:'+Copy(Text,4,Length(Text)),Empty),'Reject unsupported version');
  Check(not DecodeHandPoses('V1:FF'+Copy(Text,6,Length(Text)),Empty),'Reject invalid preset');
  Check(not DecodeHandPoses('V1:00FF7F'+Copy(Text,10,Length(Text)),Empty),'Reject angles outside joint limits');

  OpenHand := BuildEditedHand(Model,P,0);
  Bent := BuildEditedHand(Model,P,1);
  HalfPose := BuildEditedHand(Model,P,0.5);
  Base := OpenHand.Controls[hdIndex,0].StartJoint;
  Check(Dot(Subtract(OpenHand.Joints[Base].Position,Bent.Joints[Base].Position),
    Subtract(OpenHand.Joints[Base].Position,Bent.Joints[Base].Position)) < 1E-6,'Joint pivot stays fixed');
  Check(Bent.Joints[Base+3].Position.Z > HalfPose.Joints[Base+3].Position.Z+5,'Finger chain follows edit');
  Check(HalfPose.Joints[Base+3].Position.Z > OpenHand.Joints[Base+3].Position.Z+5,'Intermediate rotation');
  for I := 1 to High(Model.Joints) do
  begin
    Base := Model.Joints[I].Parent;
    PriorLength := Dot(Subtract(Model.Joints[I].Position,Model.Joints[Base].Position),
      Subtract(Model.Joints[I].Position,Model.Joints[Base].Position));
    NewLength := Dot(Subtract(HalfPose.Joints[I].Position,HalfPose.Joints[Base].Position),
      Subtract(HalfPose.Joints[I].Position,HalfPose.Joints[Base].Position));
    Check(Abs(PriorLength-NewLength) < 0.025,'Bone lengths during interpolation');
  end;
  Check(EditAvoidsFingerOverlap(OpenHand,Bent,hdIndex,Shape),'Ordinary finger curl allowed');
  P.AfterPose := P.BeforePose;
  P.AfterPose.Angles[hdIndex,0] := ClampJointAngle(hpOpen,hdIndex,0,0,285);
  Bent := BuildEditedHand(Model,P,1,False);
  Check(not EditAvoidsFingerOverlap(OpenHand,Bent,hdIndex,Shape),'Crossing index into middle is rejected');

  for Pose := Low(THandPose) to High(THandPose) do
  begin
    P.AfterPose := PresetPose(Pose);
    Bent := BuildEditedHand(Model,P,1,False);
    Stock := BuildHandPose(Model,Pose);
    for I := 0 to High(Stock.Joints) do
      Check(Dot(Subtract(Stock.Joints[I].Position,Bent.Joints[I].Position),
        Subtract(Stock.Joints[I].Position,Bent.Joints[I].Position)) < 1E-5,'Preset rotation matches original rig');
  end;
  Writeln('Editable poses: PASS');
end;

procedure CheckModels(out SkinCount: Integer; out VariantCounts: THandVariantSkinCounts);
begin
  CheckModel(SkinCount);
  CheckAppearanceModels(VariantCounts);
  CheckNailGrowth;
  CheckArmLength;
  CheckEditablePoses;
end;

end.
