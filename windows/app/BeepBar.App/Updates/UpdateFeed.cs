using System.Net.Http;
using System.Runtime.InteropServices;
using System.Xml;
using System.Xml.Linq;

namespace BeepBar.App;

/// <summary>
/// Which version the feed of WinSparkle offers. WinSparkle opens its window as soon as it is asked to install, also when
/// there is nothing new: this says beforehand whether there is. Nothing here is trusted: WinSparkle reads the feed again
/// and verifies what it downloads, so a wrong answer costs a check that was not needed.
/// </summary>
internal static class UpdateFeed
{
    private static readonly XNamespace s_sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle";

    /// <returns>Null when it could not be read, or offers nothing for this computer.</returns>
    public static Version? Read(string address, CancellationToken stop)
    {
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(30), MaxResponseContentBufferSize = 1 << 20 };
            using var answer = client.Send(new HttpRequestMessage(HttpMethod.Get, address), stop);
            answer.EnsureSuccessStatusCode();
            using var text = answer.Content.ReadAsStream(stop);
            return Newest(text, RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "windows-arm64" : "windows-x64", Environment.OSVersion.Version);
        }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or IOException or XmlException)
        {
            System.Diagnostics.Debug.WriteLine(error);
            return null;
        }
    }

    internal static Version? Newest(Stream feed, string system, Version windows)
    {
        using var reader = XmlReader.Create(feed); // refuses a DTD, which XDocument alone reads
        return XDocument.Load(reader).Descendants("item")
            .Where(item => (string?)item.Element("enclosure")?.Attribute(s_sparkle + "os") == system
                && !(Version.TryParse((string?)item.Element(s_sparkle + "minimumSystemVersion"), out var minimum) && minimum > windows))
            .Select(item => Version.TryParse((string?)item.Element(s_sparkle + "version"), out var version) ? version : null)
            .Max();
    }
}
