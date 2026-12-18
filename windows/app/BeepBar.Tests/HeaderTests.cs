using System.Text.RegularExpressions;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

public class HeaderTests
{
    // The shell's expected ABI must move together with the header (docs/windows-c-api.md, "A change to one updates the other").
    [Fact]
    public void Expected_abi_matches_the_header()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !File.Exists(Path.Combine(dir.FullName, "Sources", "BeepbarHeadless", "include", "BeepbarHeadless.h")))
            dir = dir.Parent;
        Assert.NotNull(dir);
        var header = File.ReadAllText(Path.Combine(dir!.FullName, "Sources", "BeepbarHeadless", "include", "BeepbarHeadless.h"));
        var m = Regex.Match(header, @"^#define\s+BEEPBAR_ABI_VERSION\s+\(\((\d+)u\s*<<\s*16\)\s*\|\s*(\d+)u\)", RegexOptions.Multiline);
        Assert.True(m.Success, "BEEPBAR_ABI_VERSION not found in the header");
        Assert.Equal(AbiCheck.Expected, (uint.Parse(m.Groups[1].Value) << 16) | uint.Parse(m.Groups[2].Value));
    }
}

