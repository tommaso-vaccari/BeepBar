using System.Diagnostics;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>The first run through its controls, from an empty computer to the end.</summary>
internal sealed class OnboardingCheck(ParityContext context, AppText strings)
{
    private const string Refusal = "BeepBar non può usare una cartella di OneDrive.";
    private readonly Dictionary<(int Model, long Argument), string> _documents = new(context.Documents);
    private readonly List<string> _failures = [];
    private int _signIns, _left, _done;

    public OnboardingHost Host => new()
    {
        PickFolder = () => Task.FromResult<string?>(@"C:\Users\studente\OneDrive\Corsi"), HasFiles = _ => Task.FromResult(false),
        SignIn = _ => _signIns++, LeaveSignIn = () => _left++, Done = () => _done++,
    };

    /// <summary>The state of the board, after the check has changed it.</summary>
    public void Restore(OnboardingSession session, bool isConnected)
    {
        foreach (var (key, document) in _documents) context.Documents[key] = document;
        if (!isConnected) Edit(Model.Account, account => account["state"] = "notConnected");
        Speak(session, "it");
    }

    /// <summary>As the app follows the setting of the engine: the texts first, then the page hears of it.</summary>
    public void Speak(OnboardingSession session, string language)
    {
        Edit(Model.Settings, settings => settings["language"] = language);
        strings.Use(language);
        Tell(session);
    }

    public void Move(OnboardingSession session, string site)
    {
        Edit(Model.Settings, settings => settings["moodleSite"] = site);
        Tell(session);
    }

    public async Task RefuseAsync(OnboardingSession session)
    {
        Edit(Model.Settings, settings => settings["rootPath"] = null);
        Tell(session);
        session.ChooseFolder();
        await Later();
        Edit(Model.Courses, courses => courses["rootError"] = Refusal);
        Tell(session);
    }

    public async Task RunAsync(OnboardingView view, OnboardingSession session)
    {
        Edit(Model.Settings, settings => (settings["rootPath"], settings["onboardingCompleted"]) = (null, false));
        Edit(Model.Account, account => account["state"] = "notConnected");
        Tell(session);

        Expect(view.Step == 1 && !Has("onboarding.area"), "it starts at the university, and Polimi has no areas");
        Expect(!Offers("onboarding.privacy"), "the privacy notice is not on the first step");
        Press("onboarding.university[1]");
        await Later();
        Expect(_left == 1, "a choice goes to the engine, and ends a sign-in to the university before");
        Edit(Model.Settings, settings => settings["moodleSite"] = "unipd-law");
        Tell(session);
        await Later();
        Expect(IsOn("onboarding.university[1]") && Find<ComboBox>("onboarding.area").SelectedIndex == 3, "the area is the one of the engine");
        await ListAsync();
        context.SetSite = null;
        Edit(Model.Settings, settings => settings["moodleSite"] = "polimi");
        Tell(session);

        Find<Button>("onboarding.button[0]").Focus(FocusState.Keyboard);
        var clock = Stopwatch.StartNew();
        Press("onboarding.button[0]");
        view.UpdateLayout();
        long took = clock.ElapsedMilliseconds;
        await Later();
        Expect(view.Step == 2 && !Find<Button>("onboarding.button[1]").IsEnabled, "without a folder there is no going on");
        Expect(!Offers("onboarding.privacy"), "nor on the second");
        Expect(ReferenceEquals(Focused(), Find<Button>("onboarding.folder.choose")), $"the keyboard is on the button that chooses the folder, not on {Focused()}");
        Press("onboarding.folder.choose");
        await Later();
        Edit(Model.Courses, courses => courses["rootError"] = Refusal);
        Tell(session);
        await Later();
        Expect(Find<TextBlock>("onboarding.problem").Text.Contains(Refusal, StringComparison.Ordinal), "a folder that cannot be used is explained");
        Edit(Model.Courses, courses => courses["rootError"] = null);
        Edit(Model.Settings, settings => settings["rootPath"] = @"C:\Users\studente\Documenti\Polimi");
        Tell(session);
        await Later();
        Expect(!Has("onboarding.problem") && Find<Button>("onboarding.button[1]").IsEnabled, "with a folder it goes on");
        var languages = Find<SelectorBar>("onboarding.language");
        Expect(AutomationProperties.GetName(languages) == "Lingua / Language" && languages.SelectedItem == languages.Items[1], "the switch has a name and shows the language");
        string asked = "";
        context.SetLanguage = language => { asked = language; return Status.Ok; };
        Expect(languages.Items[0].Focus(FocusState.Keyboard), "the switch takes the keyboard");
        ((ISelectionItemProvider)FrameworkElementAutomationPeer.CreatePeerForElement(languages.Items[0]).GetPattern(PatternInterface.SelectionItem)).Select();
        await Later();
        Expect(asked == "en", $"the switch sets the language of the engine, not «{asked}»");
        Speak(session, "en");
        await Later();
        Expect(view.Step == 2 && Find<TextBlock>("onboarding.title").Text == "Where should materials go?" && (string)Find<HyperlinkButton>("onboarding.guide").Content == "How it works"
            && Find<Button>("onboarding.button[1]").IsEnabled && ReferenceEquals(Focused(), languages.Items[0]), "the page speaks English at once, where it was");
        Speak(session, "it");
        await Later();
        Expect(languages.SelectedItem == languages.Items[1] && Find<TextBlock>("onboarding.title").Text == "Dove metto i materiali?", "and Italian again");
        context.Documents[(Model.Root, 0)] = FolderCheck.Document("confirm");
        Tell(session);
        await Later();
        int confirmed = 0;
        context.Folders = (name, _) => { if (name == "RootConfirm") confirmed++; return Status.Ok; };
        Expect(Find<TextBlock>("onboarding.problem").Text.Contains("Ada Prova", StringComparison.Ordinal), "the question about the folder is on the page");
        Find<Button>("onboarding.folder.confirm").Focus(FocusState.Keyboard);
        Press("onboarding.folder.confirm");
        context.Documents[(Model.Root, 0)] = """{"schemaVersion":1,"generation":8,"state":"authorized","prompt":null}""";
        Tell(session);
        await Later();
        Expect(confirmed == 1 && !Has("onboarding.folder.confirm") && Focused() is Button, "its answer goes to the engine once, and the keyboard is not lost");
        Find<Button>("onboarding.button[1]").Focus(FocusState.Keyboard);
        Press("onboarding.button[1]");
        await Later();
        Expect(ReferenceEquals(Focused(), Find<Button>("onboarding.button[1]")), "Enter after Enter goes on, and never back");

        Expect(view.Step == 3 && Find<Button>("onboarding.button[1]").IsEnabled, "the account can wait");
        Expect(Offers("onboarding.privacy"), "the privacy notice is offered before signing in");
        string? unread = await ReadNoticeAsync(Find<HyperlinkButton>("onboarding.privacy"));
        Expect(unread is null, $"the privacy notice opens and closes: {unread}");
        var signIn = Find<Button>("onboarding.account.signIn");
        signIn.Focus(FocusState.Keyboard);
        Press("onboarding.account.signIn");
        Expect(_signIns == 1, "the button signs in");
        Edit(Model.Account, account => account["state"] = "connected");
        Tell(session);
        await Later();
        Expect(!Has("onboarding.account.signIn") && ReferenceEquals(Focused(), Find<Button>("onboarding.button[1]")), "once signed in, the keyboard is on the button that ends it");
        Press("onboarding.button[0]");
        await Later();
        Expect(view.Step == 2, "back to the folder");
        Press("onboarding.button[1]");
        await Later();
        Press("onboarding.button[1]");
        Press("onboarding.button[1]");
        Expect(_done == 1, "it ends once");
        view.Reopen(); // for the capture
        if (_failures.Count > 0) throw new InvalidOperationException("Onboarding: " + string.Join("; ", _failures));
        Console.WriteLine($"Onboarding: a step in {took} ms");

        // From one university of the list to another the keyboard stays on the list, which is made again.
        async Task ListAsync()
        {
            string? refused = null;
            context.SetSite = site =>
            {
                if (site == refused) return Status.Busy;
                Move(session, site);
                return Status.Ok;
            };
            ComboBox List() => Find<ComboBox>("onboarding.university");
            ComboBox Areas() => Find<ComboBox>("onboarding.area");
            var names = (string[])List().ItemsSource;
            string Site() => session.Universities.With((string?)JsonNode.Parse(context.Documents[(Model.Settings, 0)])!["moodleSite"])!.Id;
            string Said() => AutomationProperties.GetHelpText(Find<RadioButton>("onboarding.university[1]"));
            string detail = Said(); // the same whichever university is chosen (#921)
            Expect(names.Length == session.Universities.Count - 1 && !names.Contains("Politecnico di Milano") && (string)List().SelectedItem == "Università di Padova", "the list has every university but the one above it");
            Expect(FrameworkElementAutomationPeer.CreatePeerForElement(List()).GetName() is { Length: > 0 } university && FrameworkElementAutomationPeer.CreatePeerForElement(Areas()).GetName() is { Length: > 0 } area && university != area, "both lists have a name");
            Expect(List().Focus(FocusState.Keyboard), "the list takes the keyboard");
            List().SelectedIndex = Array.IndexOf(names, "Università di Torino");
            await Later();
            Expect(Site().StartsWith("unito-", StringComparison.Ordinal) && Areas() is { Visibility: Visibility.Visible, SelectedIndex: 0 } && Said() == detail, $"another university starts from its first area, not {Site()}");
            Expect(ReferenceEquals(Focused(), List()), $"the keyboard stays on the list, not on {Focused()}");
            string turin = Site();
            await Keyboard.PressAsync(view, Windows.System.VirtualKey.Down);
            await Later();
            Expect(List().IsDropDownOpen && Site() == turin, $"an arrow on the closed list opens it and chooses nothing, not {Site()}");
            List().IsDropDownOpen = false;
            await Later();
            Areas().SelectedIndex = 3;
            await Later();
            string chosen = Site();
            Expect(chosen == session.Universities.First(each => each.Name == "Università di Torino").Sites[3].Id, "the area is chosen below");
            Tell(session);
            Expect(Site() == chosen && Areas().SelectedIndex == 3, "and stays");
            refused = "unibas";
            int basilicata = Array.IndexOf(names, session.Universities.First(each => each.Id == "unibas").Name);
            List().SelectedIndex = basilicata;
            await Later();
            Expect(Site() == chosen && (string)List().SelectedItem == "Università di Torino" && Areas().SelectedIndex == 3, "a choice that the engine refuses goes back");
            Expect(Has("onboarding.problem"), "and the page says why");
            refused = null;
            List().SelectedIndex = basilicata;
            await Later();
            Expect(Site() == "unibas" && Areas().Visibility == Visibility.Collapsed, "a university with one Moodle has no areas");
        }

        T Find<T>(string id) where T : FrameworkElement => All<T>(id).First();
        bool Has(string id) => All<FrameworkElement>(id).Any();
        bool Offers(string id) => All<HyperlinkButton>(id).Any(link => link.Visibility == Visibility.Visible);
        IEnumerable<T> All<T>(string id) where T : FrameworkElement => Look.Below(view).OfType<T>().Where(element => AutomationProperties.GetAutomationId(element) == id);
        bool IsOn(string id) => Find<RadioButton>(id).IsChecked == true;
        object? Focused() => FocusManager.GetFocusedElement(view.XamlRoot);
        void Press(string id)
        {
            var peer = FrameworkElementAutomationPeer.CreatePeerForElement(Find<Control>(id));
            if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider button) button.Invoke();
            else ((ISelectionItemProvider)peer.GetPattern(PatternInterface.SelectionItem)).Select();
        }
    }

    /// <summary>Opens the privacy notice from its link and closes it again. Says what is wrong with it, or null.</summary>
    internal static async Task<string?> ReadNoticeAsync(HyperlinkButton link)
    {
        var opened = new TaskCompletionSource<ContentDialog>();
        PrivacyNoticeDialog.Opened = dialog => opened.TrySetResult(dialog);
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(link).GetPattern(PatternInterface.Invoke)).Invoke();
        var dialog = await opened.Task;
        PrivacyNoticeDialog.Opened = null;
        bool isRead = dialog.Content is ScrollViewer { Content: TextBlock words } && words.Text == PrivacyNotice.Read("it");
        var closed = new TaskCompletionSource();
        dialog.Closed += (_, _) => closed.TrySetResult();
        // The first dialog of the process says it is open before its buttons are made.
        Button? close = null;
        for (int turn = 0; close is null && turn < 100; turn++)
        {
            await Later();
            dialog.UpdateLayout();
            close = Look.Below(dialog).OfType<Button>().FirstOrDefault(button => button.Name == "CloseButton");
        }
        if (close is null) dialog.Hide();
        else ((IInvokeProvider)new ButtonAutomationPeer(close)).Invoke();
        await closed.Task;
        await Later();
        return close is null ? "it has no button to close it" : isRead ? null : "it does not show the Italian text";
    }

    private void Expect(bool isRight, string what) { if (!isRight) _failures.Add(what); }

    private static void Tell(OnboardingSession session)
    {
        foreach (int kind in new[] { EngineEventKind.Settings, EngineEventKind.Courses, EngineEventKind.Account }) session.Published(kind);
    }

    private void Edit(int model, Action<JsonNode> edit)
    {
        var document = JsonNode.Parse(context.Documents[(model, 0)])!;
        edit(document);
        context.Documents[(model, 0)] = document.ToJsonString();
    }

    /// <summary>What a click or an answer has set in motion is done.</summary>
    internal static Task Later()
    {
        var later = new TaskCompletionSource();
        DispatcherQueue.GetForCurrentThread().TryEnqueue(DispatcherQueuePriority.Low, later.SetResult);
        return later.Task;
    }
}
