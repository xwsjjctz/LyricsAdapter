// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    // The palette and settings sheet share the same 640-DIP frame.
    // The Win2D scene paints the lens. XAML owns text, hit testing and keyboard focus.
    private SolidColorBrush Accent => new(Pref.Light ? Rgb(0, 103, 225) : Rgb(50, 121, 246));
    private SolidColorBrush Tone(double opacity) => new(Pref.Light ? Black(opacity) : White(opacity));
    private static SolidColorBrush ClearBrush() => new(Colors.Transparent);

    private static TextBlock SingleLine(string text, double size = 14, int weight = 400, double opacity = 1)
    {
        var label = Text(text, size, weight, opacity);
        label.TextWrapping = TextWrapping.NoWrap;
        label.TextTrimming = TextTrimming.CharacterEllipsis;
        return label;
    }

    private static ScrollViewer SheetScroll(UIElement content)
    {
        var view = ScrollBox(content);
        view.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;
        view.IsTabStop = false;
        view.IsVerticalRailEnabled = true;
        return view;
    }

    private static Grid Frame(string name, FrameworkElement header, FrameworkElement content, bool settings)
    {
        var shell = new Grid
        {
            Background = ClearBrush(), CornerRadius = new(22),
            Padding = new(settings ? 1 : 0), IsTabStop = settings, UseSystemFocusVisuals = false,
            TabFocusNavigation = Microsoft.UI.Xaml.Input.KeyboardNavigationMode.Cycle,
            RequestedTheme = ElementTheme.Default
        };
        AutomationProperties.SetName(shell, name);
        shell.RowDefinitions.Add(new() { Height = GridLength.Auto });
        shell.RowDefinitions.Add(new() { Height = new(1, GridUnitType.Star) });
        shell.Children.Add(header);
        shell.Children.Add(content);
        Grid.SetRow(content, 1);
        return shell;
    }

    private Button SheetButton(string name, Action? run = null, bool primary = false)
    {
        var button = Btn(name, run);
        button.FontSize = 13;
        button.Padding = new(10, 0, 10, 0);
        button.MinWidth = button.MinHeight = 0;
        button.Height = 28;
        button.CornerRadius = new(4);
        button.Background = primary ? Accent : Tone(.06);
        button.BorderBrush = primary ? ClearBrush() : Tone(.09);
        if (primary && !access.HighContrast)
        {
            var ink = new SolidColorBrush(Colors.White);
            button.Foreground = ink;
            foreach (var state in new[] { "PointerOver", "Pressed" })
            {
                button.Resources["ButtonForeground" + state] = ink;
                button.Resources["ButtonBackground" + state] = Accent;
                button.Resources["ButtonBorderBrush" + state] = Tone(.24);
            }
        }
        return button;
    }

    private Button IconButton(string name, string glyph, Action? run = null, bool primary = false, bool iconOnly = false)
    {
        var button = iconOnly ? BareButton(name, run) : SheetButton(name, run, primary);
        var icon = Symbols.Icon(glyph, 16);
        if (iconOnly)
        {
            button.Height = button.Width = 28;
            button.Content = icon;
        }
        else
        {
            var line = Stack(6, Orientation.Horizontal);
            line.Children.Add(icon);
            line.Children.Add(SingleLine(name, 13));
            button.Content = line;
        }
        return button;
    }

    private async Task<bool> ConfirmSetting(string title, string message, string accept)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.RequestedTheme, Title = title, Content = message,
            PrimaryButtonText = accept, CloseButtonText = Tr("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Close
        };
        if (!access.HighContrast)
            foreach (string state in new[] { "", "PointerOver", "Pressed" })
                dialog.Resources["AccentButtonBackground" + state] = Accent;
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    private static TextBlock StatusLine()
    {
        var status = Text("", 12, 400, .8);
        status.Visibility = Visibility.Collapsed;
        status.RegisterPropertyChangedCallback(TextBlock.TextProperty, (o, _) =>
        {
            var text = (TextBlock)o;
            text.Visibility = text.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        });
        AutomationProperties.SetLiveSetting(status, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        return status;
    }

    private Button BareButton(string name, Action? run = null)
    {
        var button = SheetButton(name, run);
        button.Padding = new(0);
        button.BorderThickness = new(0);
        button.Background = ClearBrush();
        button.Height = double.NaN;
        button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        button.VerticalContentAlignment = VerticalAlignment.Stretch;
        button.Resources["ButtonBackgroundPointerOver"] = Tone(.06);
        button.Resources["ButtonBackgroundPressed"] = Tone(.09);
        return button;
    }

    private sealed record SheetTab(Button Button, StackPanel Row, TextBlock Label, FontIcon? Icon, Border? Mark, Border Dot)
    {
        public void Select(bool selected)
        {
            Label.Opacity = selected ? 1 : .89;
            if (Mark != null)
            {
                Mark.Visibility = selected ? Visibility.Visible : Visibility.Collapsed;
                if (selected) Label.Foreground = new SolidColorBrush(Colors.White);
                else Label.ClearValue(TextBlock.ForegroundProperty);
            }
            if (Icon != null) Icon.Opacity = Label.Opacity;
            AutomationProperties.SetItemStatus(Button, selected ? Label.Text : "");
        }
    }

    private SheetTab Tab(string label, string? glyph)
    {
        var button = BareButton(label);
        bool mode = glyph == null;
        button.CornerRadius = new(mode ? 5 : 12);
        var row = Stack(5, Orientation.Horizontal);
        row.VerticalAlignment = VerticalAlignment.Center;
        row.Margin = new(mode ? 10 : 14, 0, mode ? 10 : 14, 0);
        var icon = glyph == null ? null : Symbols.Icon(glyph, 16);
        if (icon != null) row.Children.Add(icon);
        var text = SingleLine(label, 13);
        row.Children.Add(text);
        var dot = new Border
        {
            Width = 6, Height = 6, CornerRadius = new(3), Background = Accent,
            Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center
        };
        row.Children.Add(dot);
        var mark = mode ? new Border { Background = Accent, CornerRadius = new(5) } : null;
        var face = new Grid { Height = mode ? 20 : 24 };
        if (mark != null) face.Children.Add(mark);
        face.Children.Add(row);
        button.Content = face;
        return new(button, row, text, icon, mark, dot);
    }

    private Border Card(UIElement content, Thickness padding) => new()
    {
        CornerRadius = new(content is TextBlock ? 5 : 12),
        Background = Tone(.06), Padding = padding, Child = content
    };

    private Border Form(params FrameworkElement[] rows)
    {
        var list = Stack(0);
        foreach (var row in rows)
        {
            // Attach the divider to the row so hidden options leave no line.
            if (list.Children.Count > 0 && row is Grid g)
            {
                g.BorderBrush = Tone(.08);
                g.BorderThickness = new(0, 1, 0, 0);
            }
            list.Children.Add(row);
        }
        return Card(list, new(12, 0, 12, 0));
    }

    private static Grid FormRow(string label, FrameworkElement control, string? help = null)
    {
        var left = Stack(0);
        left.VerticalAlignment = VerticalAlignment.Center;
        left.Children.Add(Text(label));
        if (help != null) left.Children.Add(Text(help, 12, 400, .62));
        var row = Pair(left, control);
        row.MinHeight = 40;
        row.Padding = new(0, 5, 0, 5);
        control.VerticalAlignment = VerticalAlignment.Center;
        if (string.IsNullOrEmpty(AutomationProperties.GetName(control))) AutomationProperties.SetName(control, label);
        return row;
    }

    private void AccentControl(Control control)
    {
        if (access.HighContrast) return;
        var accent = Accent;
        if (control is ToggleSwitch toggle)
        {
            toggle.MinHeight = 0;
            toggle.Height = 30;
            toggle.Width = 40;
        }
        if (control is Slider slider)
        {
            slider.Foreground = accent;
            slider.Background = Tone(.4);
            slider.CornerRadius = new(3);
            slider.Resources["SliderTrackThemeHeight"] = 6d;
        }
        foreach (string state in new[] { "", "PointerOver", "Pressed" })
        {
            if (control is Slider)
            {
                control.Resources["SliderTrackValueFill" + state] = accent;
                control.Resources["SliderTrackFill" + state] = Tone(.4);
                control.Resources["SliderThumbBackground" + state] = accent;
            }
            if (control is ToggleSwitch)
            {
                control.Resources["ToggleSwitchFillOn" + state] = accent;
                control.Resources["ToggleSwitchStrokeOn" + state] = accent;
                control.Resources["ToggleSwitchKnobFillOn" + state] = new SolidColorBrush(Colors.White);
                control.Resources["ToggleSwitchKnobFillOff" + state] = new SolidColorBrush(Colors.White);
                control.Resources["ToggleSwitchFillOff" + state] = Tone(.16);
                control.Resources["ToggleSwitchStrokeOff" + state] = ClearBrush();
            }
        }
        if (control is ComboBox)
            control.Resources["ComboBoxItemPillFillBrush"] = accent;
        if (control is TextBox or PasswordBox)
            control.Resources["TextControlBorderBrushFocused"] = accent;
    }
}
