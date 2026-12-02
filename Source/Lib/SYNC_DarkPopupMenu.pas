unit SYNC_DarkPopupMenu;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// SYNC_Base 由来のダーク表示用ポップアップメニュー。

interface

uses System.Classes, System.Types, Winapi.Windows, Vcl.Controls, Vcl.Graphics, Vcl.Menus;

type
  TSyncDarkPopupMenu = class(TPopupMenu)
  private
    FBackground: HBRUSH;
    FPPI: Integer;
    function Scale(Value: Integer): Integer;
    procedure MeasureItem(Sender: TObject; Canvas: TCanvas; var Width, Height: Integer);
    procedure DrawItem(Sender: TObject; Canvas: TCanvas; Rect: TRect; State: TOwnerDrawState);
  protected
    procedure DoPopup(Sender: TObject); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    // Parent=nil で直下に追加する。既存項目を Parent に渡すとサブメニューになる。
    function AddItem(const Caption: string; Action: TNotifyEvent = nil;
      Parent: TMenuItem = nil): TMenuItem;
  end;

implementation

uses System.Math, Vcl.Forms;

const
  MenuColor = TColor($302B26);
  SelectionColor = TColor($544237);
  SeparatorColor = TColor($49423C);
  TextColor = TColor($F1EBE4);
  DetailColor = TColor($BEB3A9);
  DisabledColor = TColor($8A837B);
  AccentColor = TColor($EBCA81);

constructor TSyncDarkPopupMenu.Create(AOwner: TComponent);
begin
  inherited;
  OwnerDraw := True;
  AutoHotkeys := maManual;
  FPPI := 96;
  FBackground := CreateSolidBrush(ColorToRGB(MenuColor));
end;

destructor TSyncDarkPopupMenu.Destroy;
var Brush: HBRUSH;
begin
  Brush := FBackground;
  inherited;
  if Brush <> 0 then DeleteObject(Brush);
end;

function TSyncDarkPopupMenu.AddItem(const Caption: string; Action: TNotifyEvent;
  Parent: TMenuItem): TMenuItem;
begin
  if Parent = nil then Parent := Items;
  Result := TMenuItem.Create(Self);
  Result.Caption := Caption;
  Result.OnClick := Action;
  Result.OnMeasureItem := MeasureItem;
  Result.OnAdvancedDrawItem := DrawItem;
  Parent.Add(Result);
end;

procedure TSyncDarkPopupMenu.DoPopup(Sender: TObject);
var Info: TMenuInfo;
begin
  if PopupComponent is TWinControl then FPPI := TWinControl(PopupComponent).CurrentPPI
  else FPPI := Screen.PixelsPerInch;
  inherited;
  Info := Default(TMenuInfo);
  Info.cbSize := SizeOf(Info);
  Info.fMask := MIM_BACKGROUND or MIM_APPLYTOSUBMENUS;
  Info.hbrBack := FBackground;
  SetMenuInfo(Handle,Info);
end;

function TSyncDarkPopupMenu.Scale(Value: Integer): Integer;
begin
  Result := MulDiv(Value, FPPI, 96);
end;

procedure TSyncDarkPopupMenu.MeasureItem(Sender: TObject; Canvas: TCanvas;
  var Width, Height: Integer);
var Item: TMenuItem;
begin
  Item := TMenuItem(Sender);
  if Item.IsLine then
  begin
    Width := 0;
    Height := Scale(9);
    Exit;
  end;
  Canvas.Font.Name := 'Yu Gothic UI';
  Canvas.Font.Height := -Scale(12);
  Width := Canvas.TextWidth(Item.Caption) + Scale(45);
  if Item.ShortCut <> 0 then
    Inc(Width, Scale(24) + Canvas.TextWidth(ShortCutToText(Item.ShortCut)));
  Height := Max(Scale(26), Canvas.TextHeight(Item.Caption) + Scale(8));
end;

procedure TSyncDarkPopupMenu.DrawItem(Sender: TObject; Canvas: TCanvas;
  Rect: TRect; State: TOwnerDrawState);
var Item: TMenuItem; TextRect: TRect; X, Y: Integer; Text: string;
begin
  Item := TMenuItem(Sender);
  Canvas.Brush.Style := bsSolid;
  Canvas.Brush.Color := MenuColor;
  if (odSelected in State) and Item.Enabled then Canvas.Brush.Color := SelectionColor;
  Canvas.FillRect(Rect);
  Y := (Rect.Top+Rect.Bottom) div 2;
  if Item.IsLine then
  begin
    Canvas.Pen.Color := SeparatorColor;
    Canvas.MoveTo(Rect.Left+Scale(10),Y);
    Canvas.LineTo(Rect.Right-Scale(10),Y);
    Exit;
  end;
  Canvas.Font.Name := 'Yu Gothic UI';
  Canvas.Font.Height := -Scale(12);
  if Item.Enabled then Canvas.Font.Color := TextColor
  else Canvas.Font.Color := DisabledColor;
  Canvas.Brush.Style := bsClear;
  TextRect := Rect;
  Inc(TextRect.Left,Scale(27));
  Dec(TextRect.Right,Scale(16));
  Text := Item.Caption;
  DrawText(Canvas.Handle,PChar(Text),Length(Text),TextRect,
    DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  if Item.ShortCut <> 0 then
  begin
    if Item.Enabled then Canvas.Font.Color := DetailColor;
    Text := ShortCutToText(Item.ShortCut);
    DrawText(Canvas.Handle,PChar(Text),Length(Text),TextRect,
      DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  end;
  if Item.Checked then
  begin
    Canvas.Pen.Color := AccentColor;
    Canvas.Pen.Width := Max(1, Scale(2));
    X := Rect.Left+Scale(10);
    Canvas.Polyline([Point(X,Y), Point(X+Scale(3),Y+Scale(3)), Point(X+Scale(9),Y-Scale(4))]);
    Canvas.Pen.Width := 1;
  end;
  if Item.Count > 0 then
  begin
    Canvas.Pen.Color := DetailColor;
    X := Rect.Right-Scale(15);
    Canvas.Polyline([Point(X,Y-Scale(4)), Point(X+Scale(4),Y), Point(X,Y+Scale(4))]);
  end;
end;

end.
