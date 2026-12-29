using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>What only the real dialog can show about the question on the folder: its buttons send what they say, and it closes only when it is answered.</summary>
internal sealed class FolderCheck(ShellView view, FolderSession folder, Action ask, ParityContext context)
{
    /// <summary>ROOT as the engine writes it, with the longest names of its buttons.</summary>
    internal static string Document(string kind) => kind == "confirm"
        ? """{"schemaVersion":1,"generation":7,"state":"needsConfirmation","prompt":{"title":"Vuoi usare questa cartella con il tuo account?","message":"«Università» contiene già dei file. BeepBar la userà per i corsi di Ada Prova. I file già presenti restano.","menuLine":"Conferma la cartella per sincronizzare","actions":[{"kind":"confirm","title":"Usa questa cartella"},{"kind":"chooseAnotherFolder","title":"Scegli un'altra cartella…"}],"confirmationId":3,"question":"folderNotEmpty"}}"""
        : """{"schemaVersion":1,"generation":7,"state":"differentOwner","prompt":{"title":"Questa cartella è collegata a un altro account","message":"Accedi con l'account originale oppure scegli un'altra cartella. I file già presenti restano.","menuLine":"La cartella richiede attenzione","actions":[{"kind":"chooseAnotherFolder","title":"Scegli un'altra cartella…"},{"kind":"signInWithOriginalAccount","title":"Accedi con l'account originale"}],"confirmationId":null,"question":null}}""";

    public async Task RunAsync()
    {
        List<string> commands = [];
        int status = Status.Busy;
        context.Folders = (name, arguments) => { commands.Add($"{name}({string.Join(", ", arguments)})"); return status; };
        await Opening(() => { ask(); return Task.CompletedTask; });
        Expect(Dialog is { DefaultButton: ContentDialogButton.Close } && Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(view.XamlRoot) is Button { Name: "CloseButton" }, "in a question that comes by itself the keyboard is on the button that changes nothing");
        await Press("PrimaryButton");
        Expect(commands is ["RootConfirm(3)"] && Dialog is not null && Bars().Any(bar => bar.IsOpen && bar.Message.Length > 0), "while the engine is busy the question stays, and says why");
        status = Status.Ok;
        await Closing(() => Press("PrimaryButton"));
        Expect(commands.Count == 2 && Dialog is null, "the answer closes it");
        Expect(Find("page.folder") is InfoBar { IsOpen: true, Visibility: Visibility.Visible }, "the bar stays until the engine has a folder");

        await Opening(() => { Invoke((Button)Find("page.folder.action")!); return Task.CompletedTask; });
        Expect(Dialog is { DefaultButton: ContentDialogButton.Primary }, "the bar opens it again, with a default button");
        await Closing(() => Press("CloseButton"));
        Expect(commands.Count == 2 && folder.Dialog is null, "«Annulla» sends nothing");

        await Opening(() => { folder.Ask(); return Task.CompletedTask; });
        await Opening(() => { context.Documents[(Model.Root, 0)] = Document("other"); folder.Published(EngineEventKind.Courses); return Task.CompletedTask; });
        Expect(Dialog?.PrimaryButtonText == "Scegli un'altra cartella…" && commands.Count == 2, "another state takes the place of the question, without an answer");
        foreach (var button in Look.Below(Dialog!).OfType<Button>().Where(button => button.Name is "PrimaryButton" or "SecondaryButton" or "CloseButton"))
            Expect(Look.Below(button).OfType<TextBlock>().All(text => !text.IsTextTrimmed && text.ActualWidth <= button.ActualWidth - 8), $"the whole name of {button.Name} is on it");
        context.Documents[(Model.Root, 0)] = """{"schemaVersion":1,"generation":8,"state":"authorized","prompt":null}""";
        await Closing(() => { folder.Published(EngineEventKind.Courses); return Task.CompletedTask; });
        Expect(Find("page.folder") is InfoBar { Visibility: Visibility.Collapsed }, "with a folder in use the bar goes");
    }

    private ContentDialog? Dialog => Look.Below(view).OfType<ContentDialog>().FirstOrDefault();
    private IEnumerable<InfoBar> Bars() => Look.Below(Dialog!).OfType<InfoBar>();

    private async Task Opening(Func<Task> act)
    {
        var done = new TaskCompletionSource();
        view.SheetOpened = () => done.TrySetResult();
        await act();
        await done.Task;
    }

    private async Task Closing(Func<Task> act)
    {
        var done = new TaskCompletionSource();
        view.SheetClosed = () => done.TrySetResult();
        await act();
        await done.Task;
        view.SheetClosed = null;
    }

    private async Task Press(string name)
    {
        Invoke(Look.Below(Dialog!).OfType<Button>().Last(button => button.Name == name)); // an InfoBar has a CloseButton too
        var later = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, later.SetResult);
        await later.Task;
        view.UpdateLayout();
    }

    private static void Invoke(Button button) => ((IInvokeProvider)new ButtonAutomationPeer(button)).Invoke();
    private DependencyObject? Find(string id) => Look.Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);

    private static void Expect(bool isTrue, string what)
    {
        if (!isTrue) throw new InvalidOperationException($"The question about the folder does not do this:{Environment.NewLine}{what}");
    }
}
