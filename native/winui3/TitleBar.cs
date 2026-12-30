// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.UI;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private readonly Grid chrome = new() { Height = 32, VerticalAlignment = VerticalAlignment.Top, Margin = new(0, 0, 138, 0) };
    private readonly Grid dragRegion = new() { Background = new SolidColorBrush(Colors.Transparent) };
    private readonly Button focusCaption = new();
    private readonly RotateTransform chevronRotation = new() { Angle = 180 };
    private readonly SolidColorBrush captionInk = new(White(.786)), captionFill = new(White(0));
    private readonly Storyboard turnChevron = new(), hoverCaption = new();
    private bool overCaption, lightCaption, expandedCaption;

    // Match src/components/TitleBar.tsx (Windows overlay). Windows owns the
    // other three buttons, including restore and the Snap Layouts hit target.
    private void ConfigureTitleBar()
    {
        ExtendsContentIntoTitleBar = true;
        var bar = AppWindow.TitleBar;
        bar.PreferredHeightOption = TitleBarHeightOption.Standard;
        bar.ButtonBackgroundColor = bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        var icon = Symbols.Icon(Symbols.ExpandMore, 16);
        icon.Margin = new Thickness(0, -1, 0, 1);
        icon.RenderTransformOrigin = new(.5, .5);
        icon.RenderTransform = chevronRotation;
        focusCaption.Style = (Style)Application.Current.Resources["FocusCaptionButton"];
        focusCaption.Background = captionFill;
        focusCaption.Foreground = captionInk;
        focusCaption.Content = icon;
        focusCaption.Click += (_, _) => ToggleFocus();
        focusCaption.PointerEntered += (_, _) => { overCaption = true; SetCaptionColors(true); };
        focusCaption.PointerExited += (_, _) => { overCaption = false; SetCaptionColors(true); };
        dragRegion.Margin = new Thickness(0, 0, 46, 0);
        chrome.Children.Add(dragRegion);
        chrome.Children.Add(focusCaption);
        SetTitleBar(dragRegion);
        AppWindow.Changed += (_, _) =>
        {
            MeasureCaption();
            if (pendingPortrait != null) DispatcherQueue.TryEnqueue(ApplyWindowPreset);
        };
        chrome.Loaded += (_, _) =>
        {
            chrome.XamlRoot.Changed += (_, _) => MeasureCaption();
            MeasureCaption();
            chrome.DispatcherQueue.TryEnqueue(MeasureCaption);
        };
    }

    private void MeasureCaption()
    {
        if (closed || !chrome.IsLoaded) return;
        var bar = AppWindow.TitleBar;
        double scale = chrome.XamlRoot.RasterizationScale;
        // Insets are physical pixels, XAML margins are DIPs. Use the actual
        // caption inset after maximize, restore and per-monitor DPI changes.
        double left = Math.Max(0, bar.LeftInset / scale);
        double right = bar.RightInset > 0 ? bar.RightInset / scale : 138;
        if (chrome.Margin.Left != left || chrome.Margin.Right != right)
            chrome.Margin = new Thickness(left, 0, right, 0);
    }

    private void UpdateCaption(bool light)
    {
        lightCaption = light;
        var bar = AppWindow.TitleBar;
        bar.ButtonForegroundColor = light ? Rgb(27, 27, 27) : White();
        bar.ButtonInactiveForegroundColor = Ink(light, .5);
        bar.ButtonHoverBackgroundColor = Ink(light, .09);
        bar.ButtonHoverForegroundColor = Ink(light);
        AutomationProperties.SetName(focusCaption, Focusing ? Tr("退出专注模式", "Exit focus mode") :
            Tr("进入专注模式", "Enter focus mode"));
        var presets = new MenuFlyout();
        Item(presets, Tr("切换横竖屏", "Switch window orientation"), ToggleWindowOrientation, Symbols.Rotate);
        Item(presets, Tr("横屏", "Landscape") + "  1200 × 800", () => RequestWindowPreset(false));
        Item(presets, Tr("竖屏", "Portrait") + "  385 × 800", () => RequestWindowPreset(true));
        focusCaption.ContextFlyout = presets;
        SetCaptionColors(false);
        if (expandedCaption == Focusing) return;
        expandedCaption = Focusing;
        double from = chevronRotation.Angle, angle = Focusing ? 0 : 180;
        turnChevron.Stop();
        turnChevron.Children.Clear();
        chevronRotation.Angle = angle;
        if (scene?.Reduced == true) return;
        var turn = new DoubleAnimationUsingKeyFrames();
        turn.KeyFrames.Add(new DiscreteDoubleKeyFrame { Value = from, KeyTime = TimeSpan.Zero });
        turn.KeyFrames.Add(new SplineDoubleKeyFrame
        {
            Value = angle,
            KeyTime = TimeSpan.FromMilliseconds(250),
            KeySpline = new KeySpline { ControlPoint1 = new(.4, 0), ControlPoint2 = new(.2, 1) }
        });
        Storyboard.SetTarget(turn, chevronRotation);
        Storyboard.SetTargetProperty(turn, "Angle");
        turnChevron.Children.Add(turn);
        turnChevron.Begin();
    }

    private void SetCaptionColors(bool transition)
    {
        var fg = lightCaption ? Black(overCaption ? .896 : .606) : White(overCaption ? 1 : .786);
        var bg = White(overCaption ? (lightCaption ? .7 : .0512) : 0);
        var oldFg = captionInk.Color;
        var oldBg = captionFill.Color;
        hoverCaption.Stop(); hoverCaption.Children.Clear();
        captionInk.Color = fg; captionFill.Color = bg;
        if (!transition || scene?.Reduced == true) return;
        void Change(SolidColorBrush brush, Color from, Color to)
        {
            var anim = new ColorAnimation { From = from, To = to, Duration = new Duration(TimeSpan.FromMilliseconds(140)) };
            Storyboard.SetTarget(anim, brush);
            Storyboard.SetTargetProperty(anim, "Color");
            hoverCaption.Children.Add(anim);
        }
        Change(captionInk, oldFg, fg); Change(captionFill, oldBg, bg);
        hoverCaption.Begin();
    }
}
