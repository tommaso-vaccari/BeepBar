using BeepBar.Core.Interop;

namespace BeepBar.Tests;

public sealed class AccountCommandTests
{
    [Fact]
    public void Each_command_reaches_its_own_function_with_the_address_as_it_is()
    {
        var native = new FakeBeepbarNative();
        using var engine = Engine.Create(native, new FakeDispatcher(), TimeProvider.System, "{}", out _)!;
        engine.CompleteLogin("moodlemobile://token=QWJjKy8=");
        engine.CompleteLogin("moodlemobile://token=QWJjKy8=", "[]");
        engine.SignOut();
        Assert.Equal(["login moodlemobile://token=QWJjKy8=", "login moodlemobile://token=QWJjKy8=[]", "sign out"], native.Signals);
        engine.Dispose();
        Assert.Equal((Status.State, Status.State), (engine.CompleteLogin("x"), engine.SignOut()));
    }
}
