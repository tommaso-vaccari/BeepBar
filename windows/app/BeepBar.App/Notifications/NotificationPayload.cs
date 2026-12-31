using System.Xml;
using System.Xml.Linq;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What a click on a notification opens. The names stay in notifications already delivered: never rename one.</summary>
internal enum NotificationTarget { Home, Activity, Conflicts, Recordings, SignIn, SignInPolimi }

/// <summary>An engine notification as Windows wants it: the engine's texts, one button for its action and, as on the board, one to leave it.</summary>
internal static class NotificationPayload
{
    /// <param name="text">The app's strings.</param>
    public static string Xml(NotificationsItemsItem item, Func<string, string> text)
    {
        string target = item.Destination.ToString();
        var toast = new XElement("toast", new XAttribute("launch", target),
            new XElement("visual", new XElement("binding", new XAttribute("template", "ToastGeneric"), Text(item.Title), Text(item.Body))));
        if (item.ActionIds.Contains("open"))
        {
            var (label, opens, leave) = item.Kind switch
            {
                NotificationsItemsItemKind.Conflicts => ("resolve_ef1029", target, "NotificationLater"),
                NotificationsItemsItemKind.NewMaterials or NotificationsItemsItemKind.ExcludedUpdates => ("open_50fe3c", target, "NotificationIgnore"),
                NotificationsItemsItemKind.AuthenticationExpired => ("sign_in_again_3f7896", nameof(NotificationTarget.SignIn), null),
                NotificationsItemsItemKind.NewRecordings => ("open_50fe3c", target, "NotificationIgnore"),
                NotificationsItemsItemKind.RecordingsSignInExpired => ("sign_in_again_3f7896", nameof(NotificationTarget.SignInPolimi), null),
                _ => ("open_beepbar_769d77", target, (string?)null),
            };
            var actions = new XElement("actions", Button(text(label), opens, "foreground"));
            if (leave is not null) actions.Add(Button(text(leave), "dismiss", "system"));
            toast.Add(actions);
        }
        return toast.ToString(SaveOptions.DisableFormatting);
    }

    /// <summary>A study timer alert (#951): the engine's texts, and a click opens Home, where the timer is.</summary>
    public static string Timer(string title, string body) =>
        new XElement("toast", new XAttribute("launch", nameof(NotificationTarget.Home)),
            new XElement("visual", new XElement("binding", new XAttribute("template", "ToastGeneric"), Text(title), Text(body)))).ToString(SaveOptions.DisableFormatting);

    /// <summary>A notification takes the place of the one with its tag, as on the Mac: only new files pile up. It also covers one shown again after a crash.</summary>
    public static string Tag(NotificationsItemsItem item) =>
        item.Kind == NotificationsItemsItemKind.NewMaterials ? $"{item.Kind}-{item.Id}" : item.Kind.ToString();

    /// <summary>What a click asks for; Home when a newer BeepBar sent the notification.</summary>
    public static NotificationTarget Target(string argument) =>
        Enum.TryParse(argument, out NotificationTarget target) && Enum.IsDefined(target) ? target : NotificationTarget.Home;

    private static XElement Button(string label, string arguments, string activation) =>
        new("action", new XAttribute("content", label), new XAttribute("arguments", arguments), new XAttribute("activationType", activation));

    // A file name can hold characters that XML has no way to write.
    private static XElement Text(string text) => new("text", string.Concat(text.Where(c => XmlConvert.IsXmlChar(c) || char.IsSurrogate(c))));
}
