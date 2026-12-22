// Windows x64, console launcher. Payload files are embedded at build time.
using System;
using System.IO;
using System.Reflection;
using System.Text;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

[assembly: AssemblyTitle("MuseScore MCP Installer")]
[assembly: AssemblyProduct("MuseScore MCP")]
[assembly: AssemblyVersion("1.2.0.0")]
[assembly: AssemblyFileVersion("1.2.0.0")]

internal static class Installer {
    [DllImport("kernel32.dll")] static extern bool SetConsoleOutputCP(uint id);
    [DllImport("kernel32.dll")] static extern bool SetConsoleCP(uint id);
    [DllImport("kernel32.dll")] static extern uint GetConsoleCP();
    [DllImport("kernel32.dll")] static extern uint GetConsoleOutputCP();

    static void Extract(string dir, string file, string expected) {
        string path = Path.Combine(dir, file);
        using (var stream = typeof(Installer).Assembly.GetManifestResourceStream(file))
        using (var dest = new FileStream(path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None)) {
            stream.CopyTo(dest);
            dest.Position = 0;
            using (var sha = SHA256.Create()) {
                string hex = BitConverter.ToString(sha.ComputeHash(dest)).Replace("-", "").ToLowerInvariant();
                if (hex != expected) throw new InvalidDataException("Archive");
            }
        }
    }

    static int Main() {
        string dir = Path.Combine(Path.GetTempPath(), "MuseScore-MCP-" + Guid.NewGuid().ToString("N"));
        uint input = GetConsoleCP(), output = GetConsoleOutputCP();
        bool created = false;
        int code = 1;
        try {
            if (input != 0) SetConsoleCP(65001);
            if (output != 0) SetConsoleOutputCP(65001);
            Console.OutputEncoding = new UTF8Encoding(false);
            Console.WriteLine("MuseScore MCP 1.2.0 | Préparation du programme...");
            if (Directory.Exists(dir)) throw new IOException();
            Directory.CreateDirectory(dir);
            created = true;
            // EMBED
            var start = new ProcessStartInfo(Path.Combine(dir,"node.exe"),"installation.mjs");
            start.WorkingDirectory = dir;
            start.UseShellExecute = false;
            foreach (string key in new string[] {"NODE_OPTIONS","NODE_PATH","MUSESCORE_MCP_SETTINGS"}) {
                start.EnvironmentVariables.Remove(key);
            }
            using (var child = Process.Start(start)) {
                child.WaitForExit();
                code = child.ExitCode;
            }
        } catch (Exception ex) {
            Console.Error.WriteLine("Préparation impossible. Vérifiez le téléchargement et le dossier temporaire. " + ex.GetType().Name);
        } finally {
            if (created) {
                try {
                    foreach (string file in new string[] {"installation.mjs","node.exe","programme.zip","fichiers.json"})
                        File.Delete(Path.Combine(dir, file));
                    Directory.Delete(dir, false);
                } catch (IOException) {} catch (UnauthorizedAccessException) {}
            }
            if (!Console.IsInputRedirected) {
                Console.WriteLine("Appuyez sur Entrée pour fermer.");
                Console.ReadLine();
            }
            if (input != 0) SetConsoleCP(input);
            if (output != 0) SetConsoleOutputCP(output);
        }
        return code;
    }
}
