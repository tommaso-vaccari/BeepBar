using System.Text;
using BeepBar.App;

var platform = new WindowsPlatform();
var answer = CliHelp.Answer(args, typeof(CliHelp).Assembly.GetName().Version!.ToString(3), platform.IsAgentAccessSaved)
    ?? await CliClient.RunAsync(platform, args);
// Bytes, not Console.Out: the console's code page would change the names.
using var output = Console.OpenStandardOutput();
output.Write(Encoding.UTF8.GetBytes(answer.Json + "\n"));
return answer.ExitCode;
