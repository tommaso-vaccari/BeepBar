using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>What the courses folder needs from the user: a bar over every page, and the question in a dialog.</summary>
internal sealed partial class ShellView
{
    private readonly FolderSession _folder;
    private (int Id, ContentDialog View, InfoBar Problem)? _question;

    private void OnFolderBar(object sender, RoutedEventArgs e) => _folder.Ask();

    private void DrawFolder()
    {
        var notice = _folder.Notice;
        FolderBar.Visibility = notice is null ? Visibility.Collapsed : Visibility.Visible;
        FolderBar.IsOpen = notice is not null; // after it is visible, or Narrator does not say it
        (FolderBar.Title, FolderBar.Message) = (notice?.Title ?? "", notice?.Detail ?? "");

        if (_question is { } shown)
        {
            if (_folder.Dialog is { } same && same.Id == shown.Id) (shown.Problem.Message, shown.Problem.IsOpen) = (same.Problem ?? "", same.Problem is not null);
            else shown.View.Hide(); // answered or replaced: the next one opens when it is gone
            return;
        }
        if (_folder.Dialog is not { } asked || XamlRoot is null) return;
        if (Other is { } other && other != _awaited)
        {
            _awaited = other;
            other.Closed += (_, _) => DispatcherQueue.TryEnqueue(DrawSheets);
        }
        if (!IsDialogOpen) AskAboutFolder(asked);
    }

    private async void AskAboutFolder(FolderDialog asked)
    {
        var (prompt, look) = (asked.Prompt, Look.Of(this));
        var problem = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Warning, Message = asked.Problem ?? "", IsOpen = asked.Problem is not null };
        var dialog = Question(prompt.Title, prompt.Actions[0].Title, new StackPanel { Spacing = 12, Children = { Wrapped(prompt.Message), problem } });
        // One that comes by itself must not be answered by an Enter meant for the page, nor a move given up by the first button.
        // Without a default button the keyboard would start on the first one.
        dialog.DefaultButton = asked.AskedFor && prompt.Actions[0].Answer != FolderAnswer.AbandonMoves ? ContentDialogButton.Primary : ContentDialogButton.Close;
        dialog.PrimaryButtonClick += (_, args) => Answer(args, prompt.Actions[0]);
        if (prompt.Actions.Count > 1)
        {
            dialog.Resources["ContentDialogMinWidth"] = dialog.Resources["ContentDialogMaxWidth"] = Math.Min(720, XamlRoot.Size.Width - 48); // three buttons with long names
            dialog.SecondaryButtonText = prompt.Actions[1].Title;
            dialog.SecondaryButtonClick += (_, args) => Answer(args, prompt.Actions[1]);
        }
        AutomationProperties.SetAutomationId(dialog, "dialog.folder");
        _question = (asked.Id, dialog, problem);
        // «Annulla» and Esc. After another answer, or when the engine withdrew the question, the session ignores it.
        dialog.Closing += (_, args) => { if (args.Result == ContentDialogResult.None) _folder.Answer(asked.Id, null); };
        try { await ShowAsync(dialog, SheetOpened); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog opened in the meantime
        finally { _question = null; }
        SheetClosed?.Invoke();

        void Answer(ContentDialogButtonClickEventArgs args, FolderAction action)
        {
            _folder.Answer(asked.Id, action.Answer);
            args.Cancel = _folder.Dialog?.Id == asked.Id; // the engine is busy: the answer can be given again
        }
    }
}
