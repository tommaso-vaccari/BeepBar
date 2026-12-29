using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>The question about an enrolment that an agent asked for (#602).</summary>
internal sealed partial class ShellView
{
    private readonly EnrolmentSession _enrolment;
    private (string Id, ContentDialog View, Action Draw)? _enrolling;

    /// <summary>A dialog that ends with its window still draws what is waiting. That is for the next window.</summary>
    private bool _isClosed;

    private void DrawEnrolment()
    {
        if (_isClosed) return;
        if (_enrolling is { } shown)
        {
            if (_enrolment.Dialog?.Id == shown.Id) shown.Draw();
            else shown.View.Hide(); // answered, withdrawn or replaced: the next one opens when it is gone
        }
        else if (_enrolment.Dialog is { } asked && XamlRoot is not null && !IsDialogOpen) AskToEnrol(asked);
    }

    private async void AskToEnrol(EnrolmentDialog asked)
    {
        var content = new StackPanel { Spacing = 12 };
        foreach (string line in asked.Lines) content.Children.Add(Wrapped(line));
        var dialog = Question(asked.Title, asked.Confirm, content);
        dialog.Title = new TextBlock { Text = asked.Title, TextWrapping = TextWrapping.Wrap }; // as plain text the dialog cuts it after two lines
        dialog.DefaultButton = ContentDialogButton.Close;
        // Enter only ever presses «Annulla»: it may be meant for the page, the terminal or the key.
        dialog.PreviewKeyDown += (_, e) => e.Handled |= e.Key == VirtualKey.Enter && FocusManager.GetFocusedElement(XamlRoot) is not Button { Name: "CloseButton" };
        PasswordBox? key = null;
        if (asked.KeyRequired)
        {
            key = new PasswordBox { PlaceholderText = _text("EnrolKey"), MaxLength = 341 }; // the engine takes 1024 bytes, and a character is at most three
            AutomationProperties.SetName(key, key.PlaceholderText);
            key.PasswordChanged += (_, _) => Draw();
            content.Children.Add(key);
        }
        Draw();
        dialog.PrimaryButtonClick += (_, args) =>
        {
            _enrolment.Answer(asked.Id, confirmed: true, key?.Password);
            args.Cancel = _enrolment.Dialog?.Id == asked.Id; // not taken: the answer can be given again
        };
        // «Annulla» and Esc. After an answer, or when the engine withdrew the question, the session ignores it.
        dialog.Closing += (_, args) => { if (args.Result == ContentDialogResult.None) _enrolment.Answer(asked.Id, confirmed: false); };
        dialog.Opened += (_, _) => _enrolment.Opened(asked.Id);
        AutomationProperties.SetAutomationId(dialog, "dialog.enrolment");
        _enrolling = (asked.Id, dialog, Draw);
        try { await ShowAsync(dialog, SheetOpened); }
        catch (COMException error) { Debug.WriteLine(error); } // another dialog opened in the meantime
        finally
        {
            _enrolling = null;
            if (key is not null) key.Password = "";
        }
        SheetClosed?.Invoke();

        void Draw() => dialog.IsPrimaryButtonEnabled = _enrolment.CanConfirm(key?.Password);
    }
}
