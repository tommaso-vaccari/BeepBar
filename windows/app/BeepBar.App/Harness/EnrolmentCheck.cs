using BeepBar.Core.Interop;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>What only the real dialog can show about the question on an enrolment: where the keyboard is, its buttons, and that it waits for its turn.</summary>
internal sealed class EnrolmentCheck(ShellView view, EnrolmentSession session, EnrolmentRequest request, ParityContext context)
{
    internal static readonly EnrolmentRequest Request = new("a", "WeBeep", "webeep.polimi.it", 7, "Analisi matematica 2", ["Ada Prova", "Leo Prova"], KeyRequired: true, OnSite: false);
    internal static readonly EnrolmentRequest Longest = Request with
    {
        CourseName = string.Concat(Enumerable.Repeat("Laboratorio di progettazione ", 8)), Teachers = [.. Enumerable.Repeat("Maria Antonietta Prova Dimostrazione", 7)], OnSite = true,
    };

    public async Task RunAsync()
    {
        List<string> commands = [];
        context.Folders = (name, arguments) => { commands.Add($"{name}({string.Join(", ", arguments.Select(argument => argument ?? "null"))})"); return Status.Ok; };

        await Opening(() => session.Received(request));
        Expect(Dialog is { DefaultButton: ContentDialogButton.Close }, "the answer that enrols is not the default one");
        if (request.KeyRequired)
        {
            Expect(Focused is PasswordBox, $"the keyboard is in the key, not on {Focused}");
            Expect(!Button("PrimaryButton").IsEnabled, "without a key there is no yes");
            Key.Password = "chiàve";
            await Later();
            Expect(Button("PrimaryButton").IsEnabled, "with a key there is");
        }
        else Expect(Focused is Button { Name: "CloseButton" }, $"the keyboard is on the answer that changes nothing, not on {Focused}");
        await Closing(() => Press("PrimaryButton"));
        Expect(commands is [var yes] && yes == $"EnrolmentAnswer(a, True, {(request.KeyRequired ? "chiàve" : "null")})", $"one yes goes out, with the key: {string.Join("; ", commands)}");
        session.Received(request);
        await Later();
        Expect(Dialog is null, "an answered question does not come back");

        await Opening(() => session.Received(request with { Id = "b" }));
        Expect(!request.KeyRequired || Key.Password.Length == 0, "the key of the one before is gone");
        await Closing(() => Press("CloseButton"));
        Expect(commands is [_, "EnrolmentAnswer(b, False, null)"], "«Annulla» refuses, once");

        await Opening(() => session.Received(request with { Id = "c" }));
        await Opening(() => session.Received(request with { Id = "d", CourseName = "Fisica" }));
        Expect(Dialog?.Title is TextBlock { Text: "Iscriverti a “Fisica”?" }, "another request takes its place");
        await Closing(() => session.Received(null));
        Expect(Dialog is null && commands.Count == 2, "neither the one replaced nor the one withdrawn is answered");

        await Opening(() => _ = view.ShowShortcutsAsync(view.SheetOpened));
        var other = Dialog!;
        session.Received(request with { Id = "e" });
        await Later();
        Expect(Dialog == other, "the question waits for the open dialog");
        await Opening(other.Hide);
        Expect(session.Dialog is { Id: "e" } && Dialog != other, "and comes when it closes");
        await Closing(() => Press("CloseButton"));
        Expect(commands is [_, _, "EnrolmentAnswer(e, False, null)"], "it is still answered once");
    }

    private ContentDialog? Dialog => Look.Below(view).OfType<ContentDialog>().FirstOrDefault();
    private PasswordBox Key => Look.Below(Dialog!).OfType<PasswordBox>().Single();
    private object? Focused => FocusManager.GetFocusedElement(view.XamlRoot);
    private Button Button(string name) => Look.Below(Dialog!).OfType<Button>().Last(button => button.Name == name);
    private void Press(string name) => ((IInvokeProvider)new ButtonAutomationPeer(Button(name))).Invoke();

    private async Task Opening(Action act)
    {
        var done = new TaskCompletionSource();
        view.SheetOpened = () => done.TrySetResult();
        act();
        await done.Task;
        await Later();
    }

    private async Task Closing(Action act)
    {
        var done = new TaskCompletionSource();
        view.SheetClosed = () => done.TrySetResult();
        act();
        await done.Task;
        view.SheetClosed = null;
        await Later();
    }

    private async Task Later()
    {
        var later = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, later.SetResult);
        await later.Task;
        view.UpdateLayout();
    }

    private static void Expect(bool isTrue, string what)
    {
        if (!isTrue) throw new InvalidOperationException($"The question about an enrolment does not do this:{Environment.NewLine}{what}");
    }
}
