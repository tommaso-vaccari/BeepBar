using System.Text;
using BeepBar.App;

var answer = await CliClient.RunAsync(new WindowsPlatform(), args);
// Bytes, not Console.Out: the console's code page would change the names.
using var output = Console.OpenStandardOutput();
output.Write(Encoding.UTF8.GetBytes(answer.Json + "\n"));
return answer.ExitCode;
