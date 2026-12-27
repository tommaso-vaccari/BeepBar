using System.Reflection;
using System.Text.RegularExpressions;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

public class HeaderTests
{
    // The shell's expected ABI must move together with the header (docs/windows-c-api.md, "A change to one updates the other").
    [Fact]
    public void Expected_abi_matches_the_header()
    {
        var m = Regex.Match(Header(), @"^#define\s+BEEPBAR_ABI_VERSION\s+\(\((\d+)u\s*<<\s*16\)\s*\|\s*(\d+)u\)", RegexOptions.Multiline);
        Assert.True(m.Success, "BEEPBAR_ABI_VERSION not found in the header");
        Assert.Equal(AbiCheck.Expected, (uint.Parse(m.Groups[1].Value) << 16) | uint.Parse(m.Groups[2].Value));
    }

    /// <summary>Functions the app has no use for, each with why. Test-only ones belong here; none is in the header today.</summary>
    private static readonly Dictionary<string, string> Unbound = [];

    // A command without a binding is a feature Windows silently lacks: beepbar_course_set_list_visible was one, and
    // no course list was loaded at launch (review of #823, cli-abi-r2-1).
    [Fact]
    public void Every_function_of_the_header_has_a_binding()
    {
        string code = Regex.Replace(Header(), @"/\*.*?\*/|//[^\n]*|typedef[^;]*;", "", RegexOptions.Singleline);
        var declared = Regex.Matches(code, @"\b(beepbar_\w+)\s*\(").Select(match => match.Groups[1].Value).ToHashSet();
        var bound = typeof(AbiCheck).Assembly.GetType("BeepBar.Core.Interop.NativeMethods", throwOnError: true)!
            .GetMethods(BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic).Select(method => method.Name).ToHashSet();
        Assert.Contains("beepbar_abi_version", declared);
        Assert.Empty(declared.Except(bound).Except(Unbound.Keys));
        Assert.DoesNotContain(Unbound.Keys, name => !declared.Contains(name) || bound.Contains(name)); // no stale exception
    }

    private static string Header()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !File.Exists(Path.Combine(dir.FullName, "Sources", "BeepbarHeadless", "include", "BeepbarHeadless.h")))
            dir = dir.Parent;
        Assert.NotNull(dir);
        return File.ReadAllText(Path.Combine(dir!.FullName, "Sources", "BeepbarHeadless", "include", "BeepbarHeadless.h"));
    }
}
