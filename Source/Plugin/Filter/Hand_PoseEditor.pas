unit Hand_PoseEditor;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 編集する前後のポーズを保持し、3D プレビューと関節操作を提供する。

interface

uses Winapi.Windows, Winapi.Messages, System.Classes, System.Types, System.Generics.Collections,
  Vcl.Controls, Vcl.Forms, Vcl.Graphics, Vcl.StdCtrls, Vcl.Menus, Vcl.ExtCtrls,
  AviUtl2FilterTypes, Hand_Mesh, Hand_Model, Hand_Pose, Hand_Renderer,
  SYNC_DarkPopupMenu;

type
  THandPoseEditor = class;

  THandPreview = class(TCustomControl)
  private
    FEditor: THandPoseEditor;
    FBitmap: TBitmap;
    FDepth: TArray<Single>;
    FMoved: Boolean;
    FButton: TMouseButton;
    FDragging, FJointChanged: Boolean;
    FStart, FLast: TPoint;
    FYaw, FPitch, FZoom: Single;
    FRight, FDown, FAway: TVec3;
    FScale, FOriginY: Single;
    FDirty: Boolean;
    procedure Camera;
    function ProjectVector(const V: TVec3): TVec3;
    function ProjectPoint(const V: TVec3): TVec3;
    procedure RenderBitmap;
    procedure DrawBones;
    procedure SelectBone(X, Y: Integer);
    procedure MoveBone(DX, DY: Integer);
  protected
    procedure Paint; override;
    procedure Resize; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure WndProc(var Message: TMessage); override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint): Boolean; override;
  public
    constructor Create(AEditor: THandPoseEditor); reintroduce;
    destructor Destroy; override;
    procedure SetView(Yaw, Pitch: Single; ResetZoom: Boolean);
    procedure RefreshImage;
  end;

  THandPoseEditor = class(TForm)
  private
    FOwnerWindow: HWND;
    FOptions: THandDrawOptions;
    FShape: THandProportions;
    FModel: THandModel;
    FPose: TPosedHand;
    FCandidate, FResetPoses: THandPosePair;
    FUndo, FRedo: TList<THandPosePair>;
    FAfter, FShowBones: Boolean;
    FDigit: THandDigit;
    FSegment: Integer;
    FPreview: THandPreview;
    FStatus: TLabel;
    FMenu, FPresetMenu: TSyncDarkPopupMenu;
    FMenuUndo, FMenuRedo, FMenuBefore, FMenuAfter, FMenuBones, FMenuPresets: TMenuItem;
    FPresetMap: TArray<THandPose>;
    function ActivePose: PHandPoseState;
    procedure SelectEndpoint(After: Boolean);
    procedure UpdatePose;
    procedure RecordChange;
    procedure UndoRedo(Undo: Boolean);
    function CurrentPresetIndex: Integer;
    procedure PresetClick(Sender: TObject);
    procedure ResetPoses;
    procedure OpenPresets;
    procedure EditorClose(Sender: TObject; var Action: TCloseAction);
    procedure MenuClick(Sender: TObject);
    procedure MenuAt(const ScreenPoint: TPoint);
    procedure RunCommand(Key: Word);
    function ChangeJoint(DFlex, DSpread: Integer; NewGesture: Boolean): Boolean;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
    procedure CreateWnd; override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
  public
    // Pair は編集の初期値、ResetPoses はリセット先。閉じた画面から Poses を取得する。
    constructor CreateEditor(OwnerWindow: HWND;
      const Options: THandDrawOptions; const Pair, ResetPoses: THandPosePair;
      const Names: array of TFILTER_ITEM_SELECT_ITEM; const Presets: array of THandPose);
    destructor Destroy; override;
    property Poses: THandPosePair read FCandidate;
  end;

implementation

uses System.Math, System.SysUtils, Winapi.Dwmapi;

type
  TScreenVertex = record
    P, RGB: TVec3;
  end;

const
  HistoryLimit = 100;
  UndoKey = Ord('Z');
  RedoKey = Ord('Y');
  EditorPanelColor = TColor($302B26);
  EditorTextColor = TColor($F1EBE4);
  EditorHintColor = TColor($BEB3A9);
  EditorBorderColor = TColor($49423C);

constructor THandPreview.Create(AEditor: THandPoseEditor);
begin
  inherited Create(AEditor);
  FEditor := AEditor;
  FBitmap := TBitmap.Create;
  FBitmap.PixelFormat := pf32bit;
  DoubleBuffered := True;
  ControlStyle := ControlStyle - [csCaptureMouse];
  TabStop := True;
  SetView(0,0,True);
end;

destructor THandPreview.Destroy;
begin
  FBitmap.Free;
  inherited;
end;

procedure THandPreview.Camera;
var
  SY, CY, SP, CP, ArmDelta: Single;
begin
  SinCos(FYaw,SY,CY);
  SinCos(FPitch,SP,CP);
  FRight := Vec(CY,0,-SY);
  FDown := Vec(-SY*SP,CP,-CY*SP);
  FAway := Vec(SY*CP,SP,CY*CP);
  ArmDelta := HandArmSpanDelta(FEditor.FOptions.ArmLength);
  FOriginY := 76+ArmDelta*0.5;
  FScale := Max(0.01,Min(ClientHeight/(485+ArmDelta),ClientWidth/265)*FZoom*FEditor.FShape.Size);
end;

function THandPreview.ProjectVector(const V: TVec3): TVec3;
var
  P: TVec3;
begin
  P := V;
  if FEditor.FOptions.Mirrored then P.X := -P.X;
  Result := Vec(Dot(P,FRight)*FScale,Dot(P,FDown)*FScale,Dot(P,FAway));
end;

function THandPreview.ProjectPoint(const V: TVec3): TVec3;
begin
  Result := ProjectVector(Subtract(V,Vec(0,FOriginY,0)));
  Result.X := Result.X+ClientWidth*0.5;
  Result.Y := Result.Y+ClientHeight*0.49;
end;

function PackRGB(R,G,B: Single): Cardinal; inline;
begin
  Result := Cardinal(EnsureRange(Round(R*255),0,255)) shl 16 or
    Cardinal(EnsureRange(Round(G*255),0,255)) shl 8 or
    Cardinal(EnsureRange(Round(B*255),0,255));
end;

procedure THandPreview.RenderBitmap;
var
  Vertices, OutlineVertices: TArray<TScreenVertex>;
  Rows: TArray<PCardinal>;
  Palette: THandPalette;
  V: THandVertex;
  Style: THandDrawStyle;
  Fit: Single;
  W, H, I, X, Y: Integer;
  Pixel: PCardinal;

  procedure Rasterize(const Layer: TArray<TScreenVertex>; Outline: Boolean);
  var
    Triangle: THandTriangle;
    A, B, C: TScreenVertex;
    AB, AC: TVec3;
    Area, InvArea, U, T, S, Z, PX, PY: Single;
    X, Y, MinX, MinY, MaxX, MaxY, Index: Integer;
    Pixel: PCardinal;
  begin
    for Triangle in FEditor.FPose.Skin.Triangles do
    begin
      A := Layer[Triangle[0]];
      B := Layer[Triangle[1]];
      C := Layer[Triangle[2]];
      AB := Subtract(B.P,A.P);
      AC := Subtract(C.P,A.P);
      Area := AB.X*AC.Y-AB.Y*AC.X;
      if Abs(Area) < 1E-6 then Continue;
      if Outline and ((Area < 0) <> FEditor.FOptions.Mirrored) then Continue;
      InvArea := 1/Area;
      MinX := Max(0,Floor(Min(A.P.X,Min(B.P.X,C.P.X))));
      MinY := Max(0,Floor(Min(A.P.Y,Min(B.P.Y,C.P.Y))));
      MaxX := Min(W-1,Ceil(Max(A.P.X,Max(B.P.X,C.P.X))));
      MaxY := Min(H-1,Ceil(Max(A.P.Y,Max(B.P.Y,C.P.Y))));
      for Y := MinY to MaxY do
      begin
        PY := Y+0.5-A.P.Y;
        Pixel := Rows[Y];
        Inc(Pixel,MinX);
        Index := Y*W+MinX;
        for X := MinX to MaxX do
        begin
          PX := X+0.5-A.P.X;
          T := (PX*AC.Y-PY*AC.X)*InvArea;
          U := (AB.X*PY-AB.Y*PX)*InvArea;
          S := 1-T-U;
          if (T >= -1E-5) and (U >= -1E-5) and (S >= -1E-5) then
          begin
            Z := A.P.Z+T*AB.Z+U*AC.Z;
            if Z < FDepth[Index] then
            begin
              FDepth[Index] := Z;
              if Outline then Pixel^ := 0
              else Pixel^ := PackRGB(S*A.RGB.X+T*B.RGB.X+U*C.RGB.X,
                S*A.RGB.Y+T*B.RGB.Y+U*C.RGB.Y,S*A.RGB.Z+T*B.RGB.Z+U*C.RGB.Z);
            end;
          end;
          Inc(Index);
          Inc(Pixel);
        end;
      end;
    end;
  end;

begin
  Camera;
  Fit := Min(1.0,880/Max(ClientWidth,ClientHeight));
  W := Max(1,Round(ClientWidth*Fit));
  H := Max(1,Round(ClientHeight*Fit));
  FBitmap.SetSize(W,H);
  SetLength(FDepth,W*H);
  SetLength(Rows,H);
  for Y := 0 to H-1 do
  begin
    Rows[Y] := FBitmap.ScanLine[Y];
    Pixel := Rows[Y];
    for X := 0 to W-1 do
    begin
      Pixel^ := $262B33;
      Inc(Pixel);
      FDepth[Y*W+X] := 1E10;
    end;
  end;
  Style := FEditor.FOptions.Style;
  SetLength(Vertices,Length(FEditor.FPose.Skin.Vertices));
  if Style <> hdsReal then SetLength(OutlineVertices,Length(Vertices));
  Palette := HandPalette(FEditor.FOptions.Colors,FEditor.FShape,FEditor.FOptions.NailGloss);
  for I := 0 to High(Vertices) do
  begin
    V := FEditor.FPose.Skin.Vertices[I];
    Vertices[I].P := ProjectPoint(V.Position);
    Vertices[I].P.X := Vertices[I].P.X*Fit;
    Vertices[I].P.Y := Vertices[I].P.Y*Fit;
    if Style <> hdsReal then
    begin
      OutlineVertices[I].P := ProjectPoint(Add(V.Position,Scale(V.Normal,HandOutlineWidth)));
      OutlineVertices[I].P.X := OutlineVertices[I].P.X*Fit;
      OutlineVertices[I].P.Y := OutlineVertices[I].P.Y*Fit;
    end;
    V.Normal := ProjectVector(V.Normal);
    // 投影の拡大率は照明に影響させない。
    V.Normal := Normalize(Vec(V.Normal.X/FScale,V.Normal.Y/FScale,V.Normal.Z));
    Vertices[I].RGB := ShadeHandVertex(V,Palette,Style);
  end;
  if Style <> hdsReal then Rasterize(OutlineVertices,True);
  Rasterize(Vertices,False);
end;

procedure THandPreview.DrawBones;
var
  I, Parent, Chosen, R: Integer;
  A, B: TVec3;
  Joints: TArray<THandJoint>;
begin
  Joints := FEditor.FPose.Joints;
  Chosen := -1;
  if FEditor.FSegment >= 0 then
    Chosen := FEditor.FPose.Controls[FEditor.FDigit,FEditor.FSegment].StartJoint;
  Canvas.Pen.Width := Max(1,ScaleValue(2));
  Canvas.Pen.Color := RGB(242,80,85);
  for I := 0 to High(Joints) do
  begin
    Parent := Joints[I].Parent;
    if Parent < 0 then Continue;
    A := ProjectPoint(Joints[Parent].Position);
    B := ProjectPoint(Joints[I].Position);
    Canvas.MoveTo(Round(A.X),Round(A.Y));
    Canvas.LineTo(Round(B.X),Round(B.Y));
  end;
  if Chosen >= 0 then
  begin
    Canvas.Pen.Color := RGB(255,222,95);
    Canvas.Pen.Width := Max(2,ScaleValue(4));
    A := ProjectPoint(Joints[Chosen].Position);
    B := ProjectPoint(Joints[Chosen+1].Position);
    Canvas.MoveTo(Round(A.X),Round(A.Y));
    Canvas.LineTo(Round(B.X),Round(B.Y));
  end;
  Canvas.Brush.Style := bsSolid;
  Canvas.Pen.Width := 1;
  Canvas.Pen.Color := RGB(122,40,43);
  Canvas.Brush.Color := RGB(255,144,142);
  for I := 0 to High(Joints) do
  begin
    A := ProjectPoint(Joints[I].Position);
    R := ScaleValue(3);
    if (Chosen >= 0) and ((I = Chosen) or (I = Chosen+1)) then
      Canvas.Brush.Color := RGB(255,230,125)
    else Canvas.Brush.Color := RGB(255,144,142);
    Canvas.Ellipse(Round(A.X)-R,Round(A.Y)-R,Round(A.X)+R+1,Round(A.Y)+R+1);
  end;
end;

procedure THandPreview.Paint;
begin
  if (ClientWidth <= 0) or (ClientHeight <= 0) then Exit;
  if FDirty then
  begin
    RenderBitmap;
    FDirty := False;
  end;
  Canvas.StretchDraw(ClientRect,FBitmap);
  if FEditor.FShowBones then DrawBones;
end;

procedure THandPreview.Resize;
begin
  inherited;
  RefreshImage;
end;

procedure THandPreview.RefreshImage;
begin
  FDirty := True;
  Invalidate;
end;

procedure THandPreview.SetView(Yaw, Pitch: Single; ResetZoom: Boolean);
begin
  FYaw := Yaw;
  FPitch := Pitch;
  if ResetZoom then FZoom := 1/Sqrt(FEditor.FShape.Size);
  RefreshImage;
end;

procedure THandPreview.SelectBone(X, Y: Integer);
var
  D: THandDigit;
  I, J: Integer;
  A, B, V: TVec3;
  T, Distance, Best, Depth, BestDepth: Single;
begin
  FEditor.FSegment := -1;
  if not FEditor.FShowBones then Exit;
  Camera;
  Best := Sqr(ScaleValue(12));
  BestDepth := 1E10;
  for D := Low(THandDigit) to High(THandDigit) do
    for I := 0 to 2 do
    begin
      J := FEditor.FPose.Controls[D,I].StartJoint;
      A := ProjectPoint(FEditor.FPose.Joints[J].Position);
      B := ProjectPoint(FEditor.FPose.Joints[J+1].Position);
      V := Subtract(B,A);
      T := EnsureRange(((X-A.X)*V.X+(Y-A.Y)*V.Y)/Max(0.01,Sqr(V.X)+Sqr(V.Y)),0.0,1.0);
      Distance := Sqr(X-A.X-V.X*T)+Sqr(Y-A.Y-V.Y*T);
      Depth := A.Z+T*V.Z;
      if (Distance >= Best) and ((FEditor.FSegment < 0) or
        (Distance > Best+1.0) or (Depth >= BestDepth)) then Continue;
      Best := Distance;
      BestDepth := Depth;
      FEditor.FDigit := D;
      FEditor.FSegment := I;
    end;
  Invalidate;
end;

procedure THandPreview.MoveBone(DX, DY: Integer);
var
  Bone: TEditableBone;
  V, Projected, Flex, Spread: TVec3;
  P, Q, R, DF, DS, Reg, Det, Limit: Single;
begin
  if FEditor.FSegment < 0 then Exit;
  Bone := FEditor.FPose.Controls[FEditor.FDigit,FEditor.FSegment];
  V := Subtract(FEditor.FPose.Joints[Bone.StartJoint+1].Position,
    FEditor.FPose.Joints[Bone.StartJoint].Position);
  Projected := ProjectVector(V);
  if Sqr(Projected.X)+Sqr(Projected.Y) <
    Max(9.0,0.045*FScale*FScale*Dot(V,V)) then Exit;
  Flex := ProjectVector(Cross(Bone.FlexAxis,V));
  Spread := ProjectVector(Cross(Bone.SpreadAxis,V));
  Reg := Max(3.0,0.027*FScale*FScale*Dot(V,V));
  P := Sqr(Flex.X)+Sqr(Flex.Y)+Reg;
  Q := Sqr(Spread.X)+Sqr(Spread.Y)+Reg;
  R := Flex.X*Spread.X+Flex.Y*Spread.Y;
  DF := DX*Flex.X+DY*Flex.Y;
  DS := DX*Spread.X+DY*Spread.Y;
  Det := P*Q-R*R;
  Limit := 160;
  if FEditor.ChangeJoint(Round(EnsureRange((Q*DF-R*DS)/Det*(1800/Pi),-Limit,Limit)),
    Round(EnsureRange((P*DS-R*DF)/Det*(1800/Pi),-Limit,Limit)),not FJointChanged) then
    FJointChanged := True;
end;

procedure THandPreview.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited;
  if not (Button in [mbLeft,mbRight]) or FDragging then Exit;
  SetFocus;
  FButton := Button;
  FStart := Point(X,Y);
  FLast := FStart;
  FDragging := True;
  FMoved := False;
  FJointChanged := False;
  MouseCapture := True;
  if Button = mbLeft then SelectBone(X,Y);
end;

procedure THandPreview.MouseMove(Shift: TShiftState; X, Y: Integer);
begin
  inherited;
  if not FDragging then Exit;
  if not FMoved then
  begin
    FMoved := (Abs(X-FStart.X) >= Max(3,GetSystemMetrics(SM_CXDRAG))) or
      (Abs(Y-FStart.Y) >= Max(3,GetSystemMetrics(SM_CYDRAG)));
    if not FMoved then Exit;
  end;
  if FButton <> mbLeft then Exit;
  // 左ボタンを押した位置で、視点の回転と関節の操作を選ぶ。
  if FEditor.FSegment < 0 then
    SetView(FYaw+(X-FLast.X)*0.012,EnsureRange(FPitch+(Y-FLast.Y)*0.012,-1.55,1.55),False)
  else MoveBone(X-FLast.X,Y-FLast.Y);
  FLast := Point(X,Y);
end;

procedure THandPreview.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  OpenMenu: Boolean;
begin
  inherited;
  if not FDragging or (Button <> FButton) then Exit;
  OpenMenu := (Button = mbRight) and not FMoved and
    (Abs(X-FStart.X) < Max(3,GetSystemMetrics(SM_CXDRAG))) and
    (Abs(Y-FStart.Y) < Max(3,GetSystemMetrics(SM_CYDRAG)));
  FDragging := False;
  MouseCapture := False;
  if OpenMenu then FEditor.MenuAt(ClientToScreen(Point(X,Y)));
end;

procedure THandPreview.WndProc(var Message: TMessage);
begin
  if Message.Msg = WM_CAPTURECHANGED then FDragging := False;
  inherited;
end;

function THandPreview.DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
  MousePos: TPoint): Boolean;
begin
  FZoom := EnsureRange(FZoom*Power(1.12,WheelDelta/120),0.35,4.5);
  RefreshImage;
  Result := True;
end;

constructor THandPoseEditor.CreateEditor(OwnerWindow: HWND;
  const Options: THandDrawOptions; const Pair, ResetPoses: THandPosePair;
  const Names: array of TFILTER_ITEM_SELECT_ITEM; const Presets: array of THandPose);
var
  Header: TPanel;
  HintLabel: TLabel;
  I: Integer;

  function AddCommand(const Caption: string; Key: Word): TMenuItem;
  begin
    Result := FMenu.AddItem(Caption,MenuClick);
    Result.ShortCut := Key;
    Result.Tag := Key;
  end;

begin
  inherited CreateNew(nil);
  FOwnerWindow := OwnerWindow;
  FOptions := Options;
  FCandidate := Pair;
  FResetPoses := ResetPoses;
  FUndo := TList<THandPosePair>.Create;
  FRedo := TList<THandPosePair>.Create;
  FSegment := -1;
  FShowBones := True; // ボーン表示はプレビュー専用の初期状態。
  Caption := '手の演出 — ポーズ編集';
  Position := poScreenCenter;
  BorderIcons := [biSystemMenu,biMaximize];
  ClientWidth := 820;
  ClientHeight := 644;
  Constraints.MinWidth := 650;
  Constraints.MinHeight := 430;
  Color := EditorPanelColor;
  Font.Name := 'Yu Gothic UI';
  Font.Size := 10;
  Font.Color := EditorTextColor;
  KeyPreview := True;
  OnClose := EditorClose;

  Header := TPanel.Create(Self);
  Header.Parent := Self;
  Header.Align := alTop;
  Header.Height := 42;
  Header.BevelOuter := bvNone;
  Header.ParentBackground := False;
  Header.Color := EditorPanelColor;
  Header.StyleElements := [];

  FStatus := TLabel.Create(Self);
  FStatus.Parent := Header;
  FStatus.Left := 14;
  FStatus.Top := 12;
  FStatus.Transparent := True;
  FStatus.Font.Style := [fsBold];
  FStatus.StyleElements := [];

  HintLabel := TLabel.Create(Self);
  HintLabel.Parent := Header;
  HintLabel.Left := 304;
  HintLabel.Top := 12;
  HintLabel.Transparent := True;
  HintLabel.Font.Color := EditorHintColor;
  HintLabel.StyleElements := [];
  HintLabel.Caption := '右クリックでメニュー　閉じると採用';

  FShape := HandProportions(Options.Age,Options.Sex);
  FModel := VariantModel(Options.Age,Options.Sex,FShape);
  FModel.SetArmLength(Options.ArmLength);
  if Options.NailGrowth > 0 then FModel.SetNailGrowth(Options.NailGrowth);
  FPreview := THandPreview.Create(Self);
  FPreview.Parent := Self;
  FPreview.Align := alClient;

  FMenu := TSyncDarkPopupMenu.Create(Self);
  FMenu.AutoPopup := False;
  FMenu.PopupComponent := FPreview;
  FPresetMenu := TSyncDarkPopupMenu.Create(Self);
  FPresetMenu.AutoPopup := False;
  FPresetMenu.PopupComponent := FPreview;
  FMenuUndo := AddCommand('元に戻す（Undo）',UndoKey);
  FMenuRedo := AddCommand('やり直す（Redo）',RedoKey);
  FMenu.AddItem('-');
  FMenuBefore := AddCommand('ポーズ前を編集',Ord('1'));
  FMenuAfter := AddCommand('ポーズ後を編集',Ord('2'));
  FMenuPresets := FMenu.AddItem('プリセットを読み込む');
  FMenuPresets.ShortCut := Ord('P');
  SetLength(FPresetMap,Length(Presets));
  for I := 0 to High(Presets) do
  begin
    FPresetMap[I] := Presets[I];
    FMenu.AddItem(Names[I].Name,PresetClick,FMenuPresets).Tag := I;
    FPresetMenu.AddItem(Names[I].Name,PresetClick).Tag := I;
  end;
  AddCommand('編集をリセット',VK_DELETE);
  FMenuBones := AddCommand('ボーン表示切り替え',Ord('B'));
  FMenu.AddItem('-');
  AddCommand('正面表示（手の甲）',Ord('F'));
  AddCommand('背面表示（手のひら）',Ord('R'));
  AddCommand('左側面表示',Ord('L'));
  AddCommand('右側面表示',Ord('S'));
  AddCommand('アングル初期化',VK_HOME);
  FMenu.AddItem('-');
  AddCommand('閉じる（採用）',VK_ESCAPE);
  SelectEndpoint(False);
  ActiveControl := FPreview;
end;

destructor THandPoseEditor.Destroy;
begin
  FUndo.Free;
  FRedo.Free;
  inherited;
end;

procedure THandPoseEditor.CreateParams(var Params: TCreateParams);
begin
  inherited;
  if IsWindow(FOwnerWindow) then Params.WndParent := FOwnerWindow;
end;

procedure THandPoseEditor.CreateWnd;
var
  Dark: BOOL;
  CaptionColor, CaptionText, Border: COLORREF;
begin
  inherited;
  Dark := True;
  CaptionColor := ColorToRGB(EditorPanelColor);
  CaptionText := ColorToRGB(EditorTextColor);
  Border := ColorToRGB(EditorBorderColor);
  DwmSetWindowAttribute(Handle,DWMWA_USE_IMMERSIVE_DARK_MODE,@Dark,SizeOf(Dark));
  DwmSetWindowAttribute(Handle,DWMWA_CAPTION_COLOR,@CaptionColor,SizeOf(CaptionColor));
  DwmSetWindowAttribute(Handle,DWMWA_TEXT_COLOR,@CaptionText,SizeOf(CaptionText));
  DwmSetWindowAttribute(Handle,DWMWA_BORDER_COLOR,@Border,SizeOf(Border));
end;

function THandPoseEditor.ActivePose: PHandPoseState;
begin
  if FAfter then Result := @FCandidate.AfterPose else Result := @FCandidate.BeforePose;
end;

procedure THandPoseEditor.SelectEndpoint(After: Boolean);
begin
  FAfter := After;
  FSegment := -1;
  UpdatePose;
end;

function THandPoseEditor.CurrentPresetIndex: Integer;
var
  I: Integer;
begin
  for I := 0 to High(FPresetMap) do
    if FPresetMap[I] = ActivePose^.Preset then Exit(I);
  Result := -1;
end;

procedure THandPoseEditor.UpdatePose;
var
  Pair: THandPosePair;
  Text: string;
  I: Integer;
begin
  Pair.BeforePose := ActivePose^;
  Pair.AfterPose := Pair.BeforePose;
  FPose := BuildEditedHand(FModel,Pair,0);
  if FAfter then Text := 'ポーズ後' else Text := 'ポーズ前';
  I := CurrentPresetIndex;
  if I >= 0 then Text := Text+'　'+FPresetMenu.Items[I].Caption;
  if PoseHasOffsets(Pair.BeforePose) then Text := Text+'（編集済み）';
  FStatus.Caption := Text;
  FPreview.RefreshImage;
end;

procedure THandPoseEditor.RecordChange;
begin
  if FUndo.Count >= HistoryLimit then FUndo.Delete(0);
  FUndo.Add(FCandidate);
  FRedo.Clear;
end;

procedure THandPoseEditor.UndoRedo(Undo: Boolean);
var
  FromStack, ToStack: TList<THandPosePair>;
begin
  if Undo then begin FromStack := FUndo; ToStack := FRedo; end
  else begin FromStack := FRedo; ToStack := FUndo; end;
  if FromStack.Count = 0 then Exit;
  ToStack.Add(FCandidate);
  FCandidate := FromStack.Last;
  FromStack.Delete(FromStack.Count-1);
  UpdatePose;
end;

procedure THandPoseEditor.PresetClick(Sender: TObject);
var
  Pose: THandPoseState;
begin
  Pose := PresetPose(FPresetMap[TMenuItem(Sender).Tag]);
  if CompareMem(@Pose,ActivePose,SizeOf(Pose)) then Exit;
  RecordChange;
  ActivePose^ := Pose;
  UpdatePose;
end;

procedure THandPoseEditor.ResetPoses;
begin
  if CompareMem(@FResetPoses,@FCandidate,SizeOf(FCandidate)) then Exit;
  RecordChange;
  FCandidate := FResetPoses;
  UpdatePose;
end;

procedure THandPoseEditor.OpenPresets;
var
  Position: TPoint;
  I, Selected: Integer;
begin
  Selected := CurrentPresetIndex;
  for I := 0 to FPresetMenu.Items.Count-1 do
    FPresetMenu.Items[I].Checked := I = Selected;
  Position := FPreview.ClientToScreen(Point(16,16));
  FPresetMenu.Popup(Position.X,Position.Y);
end;

procedure THandPoseEditor.EditorClose(Sender: TObject; var Action: TCloseAction);
begin
  ModalResult := mrOk;
end;

procedure THandPoseEditor.MenuClick(Sender: TObject);
begin
  RunCommand(TMenuItem(Sender).Tag);
end;

procedure THandPoseEditor.MenuAt(const ScreenPoint: TPoint);
var
  I, Selected: Integer;
begin
  FMenuUndo.Enabled := FUndo.Count > 0;
  FMenuRedo.Enabled := FRedo.Count > 0;
  FMenuBefore.Checked := not FAfter;
  FMenuAfter.Checked := FAfter;
  FMenuBones.Checked := FShowBones;
  Selected := CurrentPresetIndex;
  for I := 0 to FMenuPresets.Count-1 do
    FMenuPresets[I].Checked := I = Selected;
  FMenu.Popup(ScreenPoint.X,ScreenPoint.Y);
end;

procedure THandPoseEditor.RunCommand(Key: Word);
begin
  case Key of
    UndoKey: UndoRedo(True);
    RedoKey: UndoRedo(False);
    Ord('1'): SelectEndpoint(False);
    Ord('2'): SelectEndpoint(True);
    Ord('B'):
      begin
        FShowBones := not FShowBones;
        if not FShowBones then FSegment := -1;
        FPreview.Invalidate;
      end;
    Ord('P'): OpenPresets;
    VK_DELETE: ResetPoses;
    VK_ESCAPE: Close;
    Ord('F'): FPreview.SetView(0,0,False);
    Ord('R'): FPreview.SetView(Pi,0,False);
    Ord('L'): FPreview.SetView(-Pi/2,0,False);
    Ord('S'): FPreview.SetView(Pi/2,0,False);
    VK_HOME: FPreview.SetView(0,0,True);
  end;
end;

procedure THandPoseEditor.KeyDown(var Key: Word; Shift: TShiftState);
begin
  if (Shift = []) and not (ActiveControl is TCustomEdit) then
    case Key of
      UndoKey,RedoKey,Ord('1'),Ord('2'),Ord('B'),Ord('P'),Ord('F'),Ord('R'),Ord('L'),Ord('S'),
      VK_HOME,VK_DELETE,VK_ESCAPE:
        begin
          RunCommand(Key);
          Key := 0;
          Exit;
        end;
    end;
  inherited;
end;

function THandPoseEditor.ChangeJoint(DFlex, DSpread: Integer; NewGesture: Boolean): Boolean;
var
  Pair: THandPosePair;
  Joint: ^TJointAngle;
  Angle, Prior: TJointAngle;
  Candidate: TPosedHand;
  Attempt: Integer;
begin
  Result := False;
  Pair.BeforePose := ActivePose^;
  Joint := @Pair.BeforePose.Angles[FDigit,FSegment];
  Prior := Joint^;
  for Attempt := 0 to 3 do
  begin
    Angle := ClampJointAngle(Pair.BeforePose.Preset,FDigit,FSegment,
      Prior.Flex+DFlex,Prior.Spread+DSpread);
    if (Angle.Flex = Prior.Flex) and (Angle.Spread = Prior.Spread) then Exit;
    Joint^ := Angle;
    Pair.AfterPose := Pair.BeforePose;
    Candidate := BuildEditedHand(FModel,Pair,0,False);
    if EditAvoidsFingerOverlap(FPose,Candidate,FDigit,FShape) then
    begin
      if NewGesture then RecordChange;
      ActivePose^ := Pair.BeforePose;
      UpdatePose;
      Exit(True);
    end;
    DFlex := DFlex div 2;
    DSpread := DSpread div 2;
  end;
end;

end.
