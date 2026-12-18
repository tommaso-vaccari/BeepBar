using System.Runtime.InteropServices;

// Core.Interop only loads BeepbarCore.dll (and its dependencies) from the folder of the app, never from PATH or the working directory.
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]

