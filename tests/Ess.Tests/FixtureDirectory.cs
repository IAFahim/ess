namespace Ess.Tests;

internal static class FixtureDirectory
{
    public static void Delete(string folder)
    {
        if (OperatingSystem.IsWindows())
        {
            var options = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint };
            foreach (var file in new DirectoryInfo(folder).EnumerateFiles("*", options))
            {
                if (file.IsReadOnly)
                {
                    file.IsReadOnly = false;
                }
            }
        }

        Directory.Delete(folder, recursive: true);
    }
}
