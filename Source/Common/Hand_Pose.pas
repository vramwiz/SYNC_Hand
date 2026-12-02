unit Hand_Pose;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 手のボーンを曲げ、バインド姿勢の皮膚を変形する。色と表面の細部は頂点に追従する。

interface

uses
  Hand_Model, Hand_Mesh;

type
  THandPose = (hpOpen, hpFist, hpScissors, hpPaper, hpIndex, hpThree, hpFour,
    hpThumbUp, hpMiddle, hpRing, hpLittle);

  TJointAngle = packed record
    Flex, Spread: SmallInt; // 0.1 度
  end;
  PHandPoseState = ^THandPoseState;
  THandPoseState = packed record
    Preset: THandPose;
    Angles: array[THandDigit,0..2] of TJointAngle;
  end;
  THandPosePair = packed record
    BeforePose, AfterPose: THandPoseState;
  end;

  TEditableBone = record
    StartJoint: Integer;
    FlexAxis, SpreadAxis: TVec3;
  end;
  TEditableBones = array[THandDigit,0..2] of TEditableBone;

  TPosedHand = record
    Controls: TEditableBones;
    Skin: THandMesh;
    Joints: TArray<THandJoint>;
  end;

// 基準の右手のメッシュと骨階層を指定のポーズに変形する。面のインデックスは共有する。
function BuildHandPose(const Hand: THandModel; Pose: THandPose): TPosedHand;

function PresetPose(Pose: THandPose): THandPoseState;
function PoseHasOffsets(const Pose: THandPoseState): Boolean;
function ClampJointAngle(Pose: THandPose; Digit: THandDigit; Segment: Integer;
  Flex, Spread: Integer): TJointAngle;
// Mix は 0～1。親ボーンに対する回転を補間してから、必要なら皮膚も変形する。
function BuildEditedHand(const Hand: THandModel; const Pair: THandPosePair;
  Mix: Single; IncludeSkin: Boolean = True): TPosedHand;
function EditAvoidsFingerOverlap(const Prior, Next: TPosedHand;
  Digit: THandDigit; const Shape: THandProportions): Boolean;
// ホストが保存する編集データ。読み出し時は形式・ポーズ・関節の範囲を検証する。
function EncodeHandPoses(const Pair: THandPosePair): string;
function IsLegacyHandPoses(const Data: string): Boolean;
function DecodeHandPoses(const Data: string; out Pair: THandPosePair): Boolean;

implementation

uses
  System.Math, System.SysUtils, System.Classes;

type
  TQuaternion = record
    V: TVec3;
    W: Single;
  end;

  TRigidTransform = record
    Rotation, Translation: TQuaternion; // 単位双対四元数の実部と双対部。
  end;

  TSkinBlend = record
    Sum: TRigidTransform;
    Reference: TQuaternion;
    procedure Add(const Bone: TRigidTransform; Weight: Single);
    procedure Apply(var Vertex: THandVertex);
  end;

  TFingerTrack = record
    Origin, Axis: TVec3;
    Along: array[0..3] of Single;
    Transforms: array[0..2] of TRigidTransform;
  end;

  TFingerTracks = array[THandDigit] of TFingerTrack;

  TFingerProfile = (fpClosed, fpScissors, fpFanned, fpRaised, fpHighGrip);
  TThumbProfile = (tpClosed, tpScissors, tpFanned, tpRaised, tpTucked, tpAcross, tpShort, tpClamp);
  TPalmProfile = (ppNatural, ppClosed, ppLittleSide, ppDeepGrip);
  THandPreset = record
    Thumb: TThumbProfile;
    Fingers: array[hdIndex..hdLittle] of TFingerProfile;
    Palm: TPalmProfile;
  end;

const
  Identity: TRigidTransform = (
    Rotation:(V:(X:0;Y:0;Z:0); W:1); Translation:(V:(X:0;Y:0;Z:0); W:0));

  // 表示名や選択順から独立した骨の構成。基本はバインド姿勢そのもの。
  Presets: array[hpFist..hpLittle] of THandPreset = (
    (Thumb:tpClosed;   Fingers:(fpClosed,fpClosed,fpClosed,fpClosed);         Palm:ppClosed),
    (Thumb:tpScissors; Fingers:(fpScissors,fpScissors,fpScissors,fpScissors); Palm:ppLittleSide),
    (Thumb:tpFanned;   Fingers:(fpFanned,fpFanned,fpFanned,fpFanned);         Palm:ppNatural),
    (Thumb:tpClamp;    Fingers:(fpRaised,fpClosed,fpClosed,fpClosed);         Palm:ppLittleSide),
    (Thumb:tpAcross;   Fingers:(fpRaised,fpRaised,fpRaised,fpClosed);         Palm:ppLittleSide),
    (Thumb:tpTucked;   Fingers:(fpRaised,fpRaised,fpRaised,fpRaised);         Palm:ppNatural),
    (Thumb:tpRaised;   Fingers:(fpHighGrip,fpHighGrip,fpHighGrip,fpHighGrip); Palm:ppDeepGrip),
    (Thumb:tpShort;    Fingers:(fpClosed,fpRaised,fpClosed,fpClosed);         Palm:ppClosed),
    (Thumb:tpClamp;    Fingers:(fpClosed,fpClosed,fpRaised,fpScissors);      Palm:ppClosed),
    (Thumb:tpClamp;    Fingers:(fpClosed,fpClosed,fpClosed,fpRaised);         Palm:ppClosed));

  // 4指の各骨が掌へ曲がる角度と、指を握りの内側へ寄せる成分。
  Curl: array[hdIndex..hdLittle,0..2] of Single = (
    (71,174,238), (72,175,240), (73,176,237), (72,172,225));
  HighGripCurl: array[hdIndex..hdLittle,0..2] of Single = (
    (97,169,245), (101,172,248), (102,174,246), (97,170,234));
  Inward: array[hdIndex..hdLittle] of Single = (0.071,0.004,-0.047,-0.079);

  // 骨の向き。親指を立てる場合は爪を自然な向きのまま持ち上げる。
  ThumbDirections: array[TThumbProfile,0..2] of TVec3 = (
    ((X:-9;Y:-41;Z:41), (X:22;Y:-24;Z:23), (X:29;Y:-12;Z:3)),
    ((X:-11;Y:-43;Z:38), (X:23;Y:-23;Z:24), (X:27;Y:-11;Z:-10)),
    ((X:-0.59;Y:-0.805;Z:0.03), (X:-0.50;Y:-0.865;Z:0.065), (X:-0.45;Y:-0.89;Z:0.075)),
    ((X:-0.55;Y:-0.83;Z:0.12), (X:-0.13;Y:-0.99;Z:-0.03), (X:-0.08;Y:-0.996;Z:-0.025)),
    ((X:-0.56;Y:-0.81;Z:0.18), (X:0.73;Y:-0.57;Z:0.37), (X:0.98;Y:0.17;Z:-0.10)),
    ((X:-0.17;Y:-0.94;Z:0.31), (X:0.84;Y:-0.22;Z:0.47), (X:0.97;Y:0.11;Z:-0.19)),
    ((X:-22;Y:-38;Z:38), (X:14;Y:-23;Z:29), (X:26;Y:-13;Z:5)),
    ((X:-20;Y:-39;Z:38), (X:23;Y:-19;Z:31), (X:30;Y:-5;Z:-5)));
  ThumbDorsal: array[0..2] of TVec3 = (
    (X:-0.92;Y:-0.22;Z:-0.18), (X:-0.31;Y:-0.68;Z:0.61),
    (X:-0.20;Y:-0.48;Z:0.85));

  ScissorsExtended: array[hdIndex..hdMiddle,0..2] of TVec3 = (
    ((X:-0.24;Y:-0.97;Z:-0.02), (X:-0.22;Y:-0.98;Z:0.03),
     (X:-0.17;Y:-0.985;Z:0.11)),
    ((X:0.17;Y:-0.985;Z:-0.04), (X:0.16;Y:-0.986;Z:0.05),
     (X:0.13;Y:-0.99;Z:0.12)));
  ScissorsCurl: array[hdRing..hdLittle,0..2] of Single = (
    (67,157,224), (69,162,226));

  Fanned: array[hdIndex..hdLittle,0..2] of TVec3 = (
    ((X:-0.18;Y:-1;Z:-0.02), (X:-0.17;Y:-1;Z:0.075), (X:-0.13;Y:-1;Z:0.10)),
    ((X:0.028;Y:-1;Z:-0.02), (X:0.045;Y:-1;Z:0.055), (X:0.052;Y:-1;Z:0.12)),
    ((X:0.16;Y:-1;Z:0.02), (X:0.19;Y:-1;Z:0.065), (X:0.18;Y:-1;Z:0.12)),
    ((X:0.30;Y:-1;Z:0.025), (X:0.32;Y:-1;Z:0.105), (X:0.27;Y:-1;Z:0.16)));

  Raised: array[hdIndex..hdLittle,0..2] of TVec3 = (
    ((X:-0.08;Y:-1;Z:-0.03), (X:-0.065;Y:-1;Z:0.035), (X:-0.056;Y:-1;Z:0.095)),
    ((X:0.012;Y:-1;Z:-0.03), (X:0.024;Y:-1;Z:0.04), (X:0.038;Y:-1;Z:0.12)),
    ((X:0.065;Y:-1;Z:0.05), (X:0.084;Y:-1;Z:0.15), (X:0.087;Y:-1;Z:0.22)),
    ((X:0.135;Y:-1;Z:0.06), (X:0.17;Y:-1;Z:0.12), (X:0.18;Y:-1;Z:0.19)));

function Multiply(const A, B: TQuaternion): TQuaternion;
begin
  Result.V := Hand_Mesh.Add(Cross(A.V,B.V),Hand_Mesh.Add(Scale(A.V,B.W),Scale(B.V,A.W)));
  Result.W := A.W*B.W-Dot(A.V,B.V);
end;

function Rotate(const Q: TQuaternion; const P: TVec3): TVec3;
var
  T: TVec3;
begin
  T := Scale(Cross(Q.V,P),2);
  Result := Add(P,Add(Scale(T,Q.W),Cross(Q.V,T)));
end;

function RotateBetween(const FromAxis, ToAxis: TVec3): TQuaternion;
var
  Magnitude: Single;
begin
  Result.V := Cross(FromAxis,ToAxis);
  Result.W := 1+Dot(FromAxis,ToAxis);
  Magnitude := Sqrt(Dot(Result.V,Result.V)+Sqr(Result.W));
  if Magnitude < 1E-5 then
  begin
    if Abs(FromAxis.X) < 0.8 then Result.V := Normalize(Cross(FromAxis,Vec(1,0,0)))
    else Result.V := Normalize(Cross(FromAxis,Vec(0,1,0)));
    Result.W := 0;
    Exit;
  end;
  Result.V := Scale(Result.V,1/Magnitude);
  Result.W := Result.W/Magnitude;
end;

function Perpendicular(const V, Axis: TVec3): TVec3;
begin
  Result := Normalize(Subtract(V,Scale(Axis,Dot(V,Axis))));
end;

function RollThumb(const Rotation: TQuaternion; const FromAxis, ToAxis: TVec3;
  Segment: Integer): TQuaternion;
var
  Prior, Target: TVec3;
  HalfAngle: Single;
  Roll: TQuaternion;
begin
  Prior := Rotate(Rotation,Perpendicular(Vec(0,0,-1),FromAxis));
  Target := Perpendicular(ThumbDorsal[Segment],ToAxis);
  HalfAngle := 0.5*ArcTan2(Dot(Cross(Prior,Target),ToAxis),Dot(Prior,Target));
  Roll.V := Scale(ToAxis,Sin(HalfAngle));
  Roll.W := Cos(HalfAngle);
  Result := Multiply(Roll,Rotation);
end;

function BoneTransform(const Source, Destination: TVec3; const Rotation: TQuaternion):
  TRigidTransform;
var
  Offset: TQuaternion;
begin
  Result.Rotation := Rotation;
  Offset.V := Scale(Subtract(Destination,Rotate(Rotation,Source)),0.5);
  Offset.W := 0;
  Result.Translation := Multiply(Offset,Rotation);
end;

function SegmentDirection(const Preset: THandPreset; Digit: THandDigit;
  Segment: Integer; GripRoom: Single): TVec3;
var
  Angle, X, Planar: Single;
begin
  if Digit = hdThumb then
  begin
    Result := Normalize(ThumbDirections[Preset.Thumb,Segment]);
    if (GripRoom > 0) and (Preset.Thumb in [tpClosed,tpScissors,tpClamp,tpShort]) then
    begin
      Result.Z := Result.Z+GripRoom*(0.06+0.045*Segment);
      Result := Normalize(Result);
    end
    else if (GripRoom > 0) and (Preset.Thumb = tpRaised) then
    begin
      Result.X := Result.X-0.064*GripRoom;
      Result := Normalize(Result);
    end;
    Exit;
  end;
  case Preset.Fingers[Digit] of
    fpFanned: Exit(Normalize(Fanned[Digit,Segment]));
    fpRaised: Exit(Normalize(Raised[Digit,Segment]));
    fpScissors:
      begin
        if Digit in [hdIndex,hdMiddle] then Exit(Normalize(ScissorsExtended[Digit,Segment]));
        Angle := DegToRad(ScissorsCurl[Digit,Segment]);
      end;
    fpHighGrip: Angle := DegToRad(HighGripCurl[Digit,Segment]);
  else
    Angle := DegToRad(Curl[Digit,Segment]);
  end;
  // 短い指を閉じるときは、厚みのある掌に指先が入り込まないようにカールを浅くする。
  if (GripRoom > 0) and (Segment > 0) then Angle := Angle-DegToRad((2+6*Segment)*GripRoom);
  X := Inward[Digit];
  Planar := Sqrt(1-X*X);
  Result := Vec(X,-Cos(Angle)*Planar,Sin(Angle)*Planar);
end;

function PoseFinger(const Bind: TArray<THandJoint>; var Posed: TArray<THandJoint>;
  First: Integer; const Preset: THandPreset; GripRoom: Single): TFingerTrack;
var
  Digit: THandDigit;
  I: Integer;
  RestSegment, RestDirection, Direction: TVec3;
  Rotation: TQuaternion;
begin
  Digit := Bind[First].Digit;
  Result.Origin := Bind[First].Position;
  Result.Axis := Subtract(Bind[First+3].Position,Result.Origin);
  Result.Axis.Z := 0;
  Result.Axis := Normalize(Result.Axis);
  Result.Along[0] := 0;
  for I := 0 to 2 do
  begin
    RestSegment := Subtract(Bind[First+I+1].Position,Bind[First+I].Position);
    RestDirection := Normalize(RestSegment);
    Direction := SegmentDirection(Preset,Digit,I,GripRoom);
    Rotation := RotateBetween(RestDirection,Direction);
    if (Digit = hdThumb) and not (Preset.Thumb in [tpFanned,tpRaised]) then
      Rotation := RollThumb(Rotation,RestDirection,Direction,I);
    Posed[First+I+1].Position := Add(Posed[First+I].Position,
      Scale(Direction,Sqrt(Dot(RestSegment,RestSegment))));
    Result.Transforms[I] := BoneTransform(Bind[First+I].Position,Posed[First+I].Position,Rotation);
    Result.Along[I+1] := Dot(Subtract(Bind[First+I+1].Position,Result.Origin),Result.Axis);
  end;
end;

procedure TSkinBlend.Add(const Bone: TRigidTransform; Weight: Single);
begin
  if Weight <= 0 then Exit;
  // 符号が異なる同じ回転を混ぜて、回転成分が相殺されるのを防ぐ。
  if (Reference.W = 0) and (Dot(Reference.V,Reference.V) = 0) then
    Reference := Bone.Rotation;
  if Dot(Reference.V,Bone.Rotation.V)+Reference.W*Bone.Rotation.W < 0 then
    Weight := -Weight;
  Sum.Rotation.V := Hand_Mesh.Add(Sum.Rotation.V,Scale(Bone.Rotation.V,Weight));
  Sum.Rotation.W := Sum.Rotation.W+Bone.Rotation.W*Weight;
  Sum.Translation.V := Hand_Mesh.Add(Sum.Translation.V,Scale(Bone.Translation.V,Weight));
  Sum.Translation.W := Sum.Translation.W+Bone.Translation.W*Weight;
end;

procedure TSkinBlend.Apply(var Vertex: THandVertex);
var
  Magnitude: Single;
  Conjugate, Offset: TQuaternion;
begin
  Magnitude := Sqrt(Dot(Sum.Rotation.V,Sum.Rotation.V)+Sqr(Sum.Rotation.W));
  if Magnitude < 1E-6 then Exit;
  Sum.Rotation.V := Scale(Sum.Rotation.V,1/Magnitude);
  Sum.Rotation.W := Sum.Rotation.W/Magnitude;
  Sum.Translation.V := Scale(Sum.Translation.V,1/Magnitude);
  Sum.Translation.W := Sum.Translation.W/Magnitude;
  Conjugate.V := Scale(Sum.Rotation.V,-1);
  Conjugate.W := Sum.Rotation.W;
  Offset := Multiply(Sum.Translation,Conjugate);
  Vertex.Position := Hand_Mesh.Add(Rotate(Sum.Rotation,Vertex.Position),Scale(Offset.V,2));
  Vertex.Normal := Rotate(Sum.Rotation,Vertex.Normal);
end;

function SmoothStep(Low, High, Value: Single): Single;
var
  T: Single;
begin
  T := EnsureRange((Value-Low)/(High-Low),0.0,1.0);
  Result := T*T*(3-2*T);
end;

function AddFingerBlend(var Blend: TSkinBlend; const Track: TFingerTrack;
  const Point: TVec3; Amount: Single; Digit: THandDigit): Single;
var
  S, BaseReach, HalfSpan, T1, T2: Single;
begin
  if Amount <= 0 then Exit(0);
  S := Dot(Subtract(Point,Track.Origin),Track.Axis);
  BaseReach := 15;
  if Digit = hdThumb then BaseReach := 22;
  Result := SmoothStep(-BaseReach,BaseReach,S)*Amount;
  if Result <= 0 then Exit;

  HalfSpan := 0.48*Min(Track.Along[1],Track.Along[2]-Track.Along[1]);
  T1 := SmoothStep(Track.Along[1]-HalfSpan,Track.Along[1]+HalfSpan,S);
  HalfSpan := 0.46*Min(Track.Along[2]-Track.Along[1],Track.Along[3]-Track.Along[2]);
  T2 := SmoothStep(Track.Along[2]-HalfSpan,Track.Along[2]+HalfSpan,S);
  Blend.Add(Track.Transforms[0],Result*(1-T1));
  Blend.Add(Track.Transforms[1],Result*T1*(1-T2));
  Blend.Add(Track.Transforms[2],Result*T1*T2);
end;

procedure CupPalm(var Vertex: THandVertex; Profile: TPalmProfile);
var
  P: TVec3;
  Across, Along, Depth: Single;
begin
  P := Vertex.Position;
  if Profile = ppDeepGrip then
  begin
    if (P.Y < -24) or (P.Y > 47) or (P.Z <= 2) or (P.Z >= 57) then Exit;
    // 親指を立てた握りでは、深く曲がった4指に合わせて掌をふくらませる。
    Across := 1-SmoothStep(36,62,Abs(P.X-5));
    Along := SmoothStep(-24,-2,P.Y)*(1-SmoothStep(15,47,P.Y));
    Depth := SmoothStep(2,16,P.Z)*(1-SmoothStep(26,57,P.Z));
    Vertex.Position.Z := P.Z+17*Across*Along*Depth;
    Exit;
  end;
  if (P.Y < -24) or (P.Y > 41) or (P.Z <= 2) or (P.Z >= 43) then Exit;
  // 指を強く曲げたときに、指の付け根寄りの掌がわずかに盛り上がる。
  Across := 1-SmoothStep(36,62,Abs(P.X-5));
  if Profile = ppLittleSide then Across := Across*SmoothStep(-7,31,P.X);
  Along := SmoothStep(-24,-2,P.Y)*(1-SmoothStep(6,41,P.Y));
  Depth := SmoothStep(2,16,P.Z)*(1-SmoothStep(24,43,P.Z));
  Vertex.Position.Z := P.Z+11*Across*Along*Depth;
end;

procedure RefreshNormals(var Skin: THandMesh; const BindVertices: TArray<THandVertex>);
var
  Normals: TArray<TVec3>;
  Triangle: THandTriangle;
  A, B, C, N, Rest: TVec3;
  I: Integer;
begin
  SetLength(Normals,Length(Skin.Vertices));
  for Triangle in Skin.Triangles do
  begin
    A := Skin.Vertices[Triangle[0]].Position;
    B := Skin.Vertices[Triangle[1]].Position;
    C := Skin.Vertices[Triangle[2]].Position;
    N := Cross(Subtract(B,A),Subtract(C,A));
    for I in Triangle do Normals[I] := Add(Normals[I],N);
  end;
  for I := 0 to High(Skin.Vertices) do
  begin
    A := Skin.Vertices[I].Position;
    Rest := BindVertices[I].Position;
    // 変形していない前腕・手首では、基準姿勢の法線も維持する。
    if (A.X = Rest.X) and (A.Y = Rest.Y) and (A.Z = Rest.Z) then Continue;
    Skin.Vertices[I].Normal := Normalize(Add(Scale(Skin.Vertices[I].Normal,0.62),
      Scale(Normalize(Normals[I]),0.38)));
  end;
end;

function PalmProfile(Pose: THandPose): TPalmProfile;
begin
  if Pose = hpOpen then Exit(ppNatural);
  Result := Presets[Pose].Palm;
end;

procedure DeformSkin(const Hand: THandModel; const Tracks: TFingerTracks;
  PalmBefore, PalmAfter: TPalmProfile; Mix: Single; out Skin: THandMesh);
var
  I: Integer;
  Digit: THandDigit;
  Blend: TSkinBlend;
  Amount: Single;
  Other: THandVertex;
begin
  Skin.Vertices := Copy(Hand.Skin.Vertices);
  Skin.Triangles := Hand.Skin.Triangles;
  for I := 0 to High(Skin.Vertices) do
  begin
    Blend := Default(TSkinBlend);
    Amount := 0;
    for Digit := Low(THandDigit) to High(THandDigit) do
      Amount := Amount+AddFingerBlend(Blend,Tracks[Digit],Hand.Skin.Vertices[I].Position,
        Hand.DigitWeights[I][Digit],Digit);
    if Amount > 0 then
    begin
      Blend.Add(Identity,Max(0,1-Amount));
      Blend.Apply(Skin.Vertices[I]);
    end;
    Other := Skin.Vertices[I];
    if PalmBefore <> ppNatural then CupPalm(Skin.Vertices[I],PalmBefore);
    if (Mix > 0) and (PalmAfter <> PalmBefore) then
    begin
      if PalmAfter <> ppNatural then CupPalm(Other,PalmAfter);
      Skin.Vertices[I].Position := Add(Scale(Skin.Vertices[I].Position,1-Mix),
        Scale(Other.Position,Mix));
    end;
  end;
  RefreshNormals(Skin,Hand.Skin.Vertices);
end;

function BuildHandPose(const Hand: THandModel; Pose: THandPose): TPosedHand;
var
  Tracks: TFingerTracks;
  Preset: THandPreset;
  I: Integer;
  Joint: THandJoint;
begin
  Result.Controls := Default(TEditableBones);
  if Pose = hpOpen then
  begin
    Result.Skin := Hand.Skin;
    Result.Joints := Hand.Joints;
    Exit;
  end;
  Preset := Presets[Pose];
  Result.Joints := Copy(Hand.Joints);

  for I := 0 to High(Hand.Joints) do
  begin
    Joint := Hand.Joints[I];
    if ((Joint.Digit = hdThumb) and (Joint.Kind = hjMetacarpalBase)) or
      ((Joint.Digit <> hdThumb) and (Joint.Kind = hjKnuckle)) then
      Tracks[Joint.Digit] := PoseFinger(Hand.Joints,Result.Joints,I,Preset,Hand.GripRoom);
  end;

  DeformSkin(Hand,Tracks,Preset.Palm,Preset.Palm,0,Result.Skin);
end;

function PresetPose(Pose: THandPose): THandPoseState;
begin
  Result := Default(THandPoseState);
  Result.Preset := Pose;
end;

function PoseHasOffsets(const Pose: THandPoseState): Boolean;
var
  Digit: THandDigit;
  Segment: Integer;
begin
  for Digit := Low(THandDigit) to High(THandDigit) do
    for Segment := 0 to 2 do
      if (Pose.Angles[Digit,Segment].Flex <> 0) or (Pose.Angles[Digit,Segment].Spread <> 0) then
        Exit(True);
  Result := False;
end;

function ClampJointAngle(Pose: THandPose; Digit: THandDigit; Segment: Integer;
  Flex, Spread: Integer): TJointAngle;
const
  MaxFlex: array[0..2] of Integer = (1160,1230,900);
  MinFlex: array[0..2] of Integer = (-310,-205,-175);
  FingerSpread: array[0..2] of Integer = (380,135,105);
  ThumbMinFlex: array[0..2] of Integer = (-520,-460,-430);
  ThumbMaxFlex: array[0..2] of Integer = (590,560,500);
  ThumbSpread: array[0..2] of Integer = (440,390,155);
var
  A, B: Single;
  Current, SpreadMax: Integer;
begin
  if Digit = hdThumb then
  begin
    SpreadMax := ThumbSpread[Segment];
    Result.Flex := EnsureRange(Flex,ThumbMinFlex[Segment],ThumbMaxFlex[Segment]);
  end
  else
  begin
    Current := 0;
    if Pose <> hpOpen then
    begin
      A := 0;
      if Segment > 0 then
        with SegmentDirection(Presets[Pose],Digit,Segment-1,0) do A := ArcTan2(Z,-Y);
      with SegmentDirection(Presets[Pose],Digit,Segment,0) do B := ArcTan2(Z,-Y);
      Current := Round(RadToDeg(B-A)*10);
      if Current < -1800 then Inc(Current,3600);
    end;
    SpreadMax := FingerSpread[Segment];
    Result.Flex := EnsureRange(Flex,Min(0,MinFlex[Segment]-Current),Max(0,MaxFlex[Segment]-Current));
  end;
  Result.Spread := EnsureRange(Spread,-SpreadMax,SpreadMax);
end;

// ホストが保存する編集データ。読み出し時は形式・ポーズ・関節の範囲を検証する。
function EncodeHandPoses(const Pair: THandPosePair): string;
begin
  SetLength(Result,3+2*SizeOf(Pair));
  Result[1] := 'V';
  Result[2] := '2';
  Result[3] := ':';
  BinToHex(PAnsiChar(@Pair),PWideChar(Result)+3,SizeOf(Pair));
end;

function IsLegacyHandPoses(const Data: string): Boolean;
begin
  Result := Copy(Data,1,3) = 'V1:';
end;

function DecodeHandPoses(const Data: string; out Pair: THandPosePair): Boolean;
var
  First, Last: Byte;
  Digit: THandDigit;
  I: Integer;
  A, Limit: TJointAngle;
begin
  Pair := Default(THandPosePair);
  Result := False;
  if (Length(Data) <> 3+2*SizeOf(Pair)) or
    not (IsLegacyHandPoses(Data) or (Copy(Data,1,3) = 'V2:')) then Exit;
  if HexToBin(PWideChar(Data)+3,PAnsiChar(@Pair),SizeOf(Pair)) <> SizeOf(Pair) then Exit;
  First := PByte(@Pair.BeforePose)^;
  Last := PByte(@Pair.AfterPose)^;
  if (First > Byte(High(THandPose))) or (Last > Byte(High(THandPose))) then Exit;
  for Digit := Low(THandDigit) to High(THandDigit) do
    for I := 0 to 2 do
    begin
      A := Pair.BeforePose.Angles[Digit,I];
      Limit := ClampJointAngle(Pair.BeforePose.Preset,Digit,I,A.Flex,A.Spread);
      if (Limit.Flex <> A.Flex) or (Limit.Spread <> A.Spread) then Exit;
      A := Pair.AfterPose.Angles[Digit,I];
      Limit := ClampJointAngle(Pair.AfterPose.Preset,Digit,I,A.Flex,A.Spread);
      if (Limit.Flex <> A.Flex) or (Limit.Spread <> A.Spread) then Exit;
    end;
  Result := True;
end;

function AxisAngle(const Axis: TVec3; Angle: SmallInt): TQuaternion;
var
  Half: Single;
begin
  Half := Angle*(Pi/3600);
  Result.V := Scale(Axis,Sin(Half));
  Result.W := Cos(Half);
end;

function Conjugate(const Q: TQuaternion): TQuaternion;
begin
  Result.V := Scale(Q.V,-1);
  Result.W := Q.W;
end;

function Slerp(const A, B: TQuaternion; Mix: Single): TQuaternion;
var
  Cosine, Angle, WA, WB, Magnitude, SignB: Single;
begin
  if Mix <= 0 then Exit(A);
  if Mix >= 1 then Exit(B);
  Cosine := Dot(A.V,B.V)+A.W*B.W;
  SignB := 1;
  if Cosine < 0 then SignB := -1;
  Cosine := Abs(Cosine);
  WA := 1-Mix;
  WB := Mix;
  if Cosine < 0.9995 then
  begin
    Angle := ArcCos(Cosine);
    WA := Sin(WA*Angle)/Sin(Angle);
    WB := Sin(WB*Angle)/Sin(Angle);
  end;
  WB := WB*SignB;
  Result.V := Add(Scale(A.V,WA),Scale(B.V,WB));
  Result.W := A.W*WA+B.W*WB;
  Magnitude := 1/Sqrt(Dot(Result.V,Result.V)+Sqr(Result.W));
  Result.V := Scale(Result.V,Magnitude);
  Result.W := Result.W*Magnitude;
end;

function PresetJointRotation(Pose: THandPose; Digit: THandDigit; Segment: Integer;
  GripRoom: Single; const RestAxis: TVec3): TQuaternion;
var
  Direction: TVec3;
begin
  if Pose = hpOpen then Exit(Identity.Rotation);
  Direction := SegmentDirection(Presets[Pose],Digit,Segment,GripRoom);
  Result := RotateBetween(RestAxis,Direction);
  if (Digit = hdThumb) and not (Presets[Pose].Thumb in [tpFanned,tpRaised]) then
    Result := RollThumb(Result,RestAxis,Direction,Segment);
end;

function BuildEditedHand(const Hand: THandModel; const Pair: THandPosePair;
  Mix: Single; IncludeSkin: Boolean): TPosedHand;
const
  SpreadAxis: TVec3 = (X:0;Y:0;Z:1);
var
  Tracks: TFingerTracks;
  Track: ^TFingerTrack;
  Joint: THandJoint;
  J, I: Integer;
  Digit: THandDigit;
  BeforeWorld, AfterWorld, World, Basis, A, B, Q, Next: TQuaternion;
  BeforeAngle, AfterAngle: TJointAngle;
  Rest, RestAxis, FlexAxis: TVec3;
begin
  if IsNan(Mix) then Mix := 0;
  Mix := EnsureRange(Mix,0.0,1.0);
  Result.Joints := Copy(Hand.Joints);
  for J := 0 to High(Hand.Joints) do
  begin
    Joint := Hand.Joints[J];
    Digit := Joint.Digit;
    if not (((Digit = hdThumb) and (Joint.Kind = hjMetacarpalBase)) or
      ((Digit <> hdThumb) and (Joint.Kind = hjKnuckle))) then Continue;
    Track := @Tracks[Digit];
    Track^.Origin := Joint.Position;
    Track^.Axis := Subtract(Hand.Joints[J+3].Position,Joint.Position);
    Track^.Axis.Z := 0;
    Track^.Axis := Normalize(Track^.Axis);
    Track^.Along[0] := 0;
    BeforeWorld := Identity.Rotation;
    AfterWorld := Identity.Rotation;
    World := Identity.Rotation;
    for I := 0 to 2 do
    begin
      Rest := Subtract(Hand.Joints[J+I+1].Position,Hand.Joints[J+I].Position);
      RestAxis := Normalize(Rest);
      FlexAxis := Normalize(Cross(RestAxis,SpreadAxis));
      BeforeAngle := Pair.BeforePose.Angles[Digit,I];
      AfterAngle := Pair.AfterPose.Angles[Digit,I];
      Next := PresetJointRotation(Pair.BeforePose.Preset,Digit,I,Hand.GripRoom,RestAxis);
      A := Multiply(Conjugate(BeforeWorld),Next);
      BeforeWorld := Next;
      Q := Multiply(A,AxisAngle(SpreadAxis,BeforeAngle.Spread));
      Result.Controls[Digit,I].StartJoint := J+I;
      Result.Controls[Digit,I].SpreadAxis := Rotate(Multiply(World,A),SpreadAxis);
      Result.Controls[Digit,I].FlexAxis := Rotate(Multiply(World,Q),FlexAxis);
      A := Multiply(Q,AxisAngle(FlexAxis,BeforeAngle.Flex));
      Next := PresetJointRotation(Pair.AfterPose.Preset,Digit,I,Hand.GripRoom,RestAxis);
      B := Multiply(Conjugate(AfterWorld),Next);
      AfterWorld := Next;
      Basis := Multiply(B,AxisAngle(SpreadAxis,AfterAngle.Spread));
      B := Multiply(Basis,AxisAngle(FlexAxis,AfterAngle.Flex));
      World := Multiply(World,Slerp(A,B,Mix));
      Result.Joints[J+I+1].Position := Add(Result.Joints[J+I].Position,Rotate(World,Rest));
      Track^.Transforms[I] := BoneTransform(Hand.Joints[J+I].Position,
        Result.Joints[J+I].Position,World);
      Track^.Along[I+1] := Dot(Subtract(Hand.Joints[J+I+1].Position,Joint.Position),Track^.Axis);
    end;
  end;
  if IncludeSkin then
    DeformSkin(Hand,Tracks,PalmProfile(Pair.BeforePose.Preset),PalmProfile(Pair.AfterPose.Preset),
      Mix,Result.Skin);
end;

function PointSegmentDistance(const P, A, B: TVec3): Single;
var
  V, W: TVec3;
begin
  V := Subtract(B,A);
  W := Subtract(P,A);
  W := Subtract(W,Scale(V,EnsureRange(Dot(V,W)/Max(0.001,Dot(V,V)),0.0,1.0)));
  Result := Dot(W,W);
end;

function SegmentDistance(const A, B, C, D: TVec3): Single;
var
  U, V, W: TVec3;
  UU, UV, VV, UW, VW, Det, S, T: Single;
begin
  U := Subtract(B,A);
  V := Subtract(D,C);
  W := Subtract(A,C);
  UU := Dot(U,U);
  UV := Dot(U,V);
  VV := Dot(V,V);
  UW := Dot(U,W);
  VW := Dot(V,W);
  Det := UU*VV-UV*UV;
  Result := Min(Min(PointSegmentDistance(A,C,D),PointSegmentDistance(B,C,D)),
    Min(PointSegmentDistance(C,A,B),PointSegmentDistance(D,A,B)));
  if Det <= 0.001 then Exit;
  S := (UV*VW-VV*UW)/Det;
  T := (UU*VW-UV*UW)/Det;
  if (S >= 0) and (S <= 1) and (T >= 0) and (T <= 1) then
  begin
    W := Add(W,Subtract(Scale(U,S),Scale(V,T)));
    Result := Min(Result,Dot(W,W));
  end;
end;

function FingerClearance(const Pose: TPosedHand; A, B: THandDigit; I,J: Integer): Single;
var
  P, Q, R, S: TVec3;
  First: Integer;
begin
  First := Pose.Controls[A,I].StartJoint;
  P := Pose.Joints[First].Position;
  Q := Pose.Joints[First+1].Position;
  if I = 0 then P := Add(P,Scale(Subtract(Q,P),0.34));
  First := Pose.Controls[B,J].StartJoint;
  R := Pose.Joints[First].Position;
  S := Pose.Joints[First+1].Position;
  if J = 0 then R := Add(R,Scale(Subtract(S,R),0.34));
  Result := Sqrt(SegmentDistance(P,Q,R,S));
end;

function EditAvoidsFingerOverlap(const Prior, Next: TPosedHand;
  Digit: THandDigit; const Shape: THandProportions): Boolean;
const
  CoreRadius: array[THandDigit,0..2] of Single = (
    (10,10,8), (10,9,7.5), (10,9,7.5), (9.5,8.5,7), (8.5,7.5,6));
var
  Other: THandDigit;
  I, J: Integer;
  Distance, Limit, Width: Single;
begin
  // 表面が触れる動きは許容し、骨に近い領域の重なりが増える動きだけを抑える。
  Width := 0.75*Min(Shape.FingerWidth,Sqrt(Shape.Thickness*Shape.FingerWidth));
  for Other := Low(THandDigit) to High(THandDigit) do
    if Other <> Digit then
      for I := 0 to 2 do
        for J := 0 to 2 do
        begin
          Limit := (CoreRadius[Digit,I]+CoreRadius[Other,J])*Width;
          Distance := FingerClearance(Next,Digit,Other,I,J);
          if (Distance < Limit) and (Distance < FingerClearance(Prior,Digit,Other,I,J)-0.03) then
            Exit(False);
        end;
  Result := True;
end;

end.
