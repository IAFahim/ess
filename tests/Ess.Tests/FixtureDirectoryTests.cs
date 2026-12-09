using Xunit;

namespace Ess.Tests;

public sealed class FixtureDirectoryTests
{
    [Fact]
    public void ReadOnlyObjectsCanBeRemovedWithoutTouchingTheSibling()
    {
        var parent = Directory.CreateTempSubdirectory("ess-fixture-delete-");
        try
        {
            var fixture = parent.CreateSubdirectory("fixture");
            var objects = fixture.CreateSubdirectory("objects");
            var gitObject = new FileInfo(Path.Combine(objects.FullName, "sample"));
            var sibling = new FileInfo(Path.Combine(parent.FullName, "keep"));
            File.WriteAllText(gitObject.FullName, "object");
            File.WriteAllText(sibling.FullName, "keep");
            gitObject.IsReadOnly = true;
            sibling.IsReadOnly = true;

            FixtureDirectory.Delete(fixture.FullName);

            Assert.False(Directory.Exists(fixture.FullName));
            Assert.Equal("keep", File.ReadAllText(sibling.FullName));
            sibling.Refresh();
            Assert.True(sibling.IsReadOnly);
        }
        finally
        {
            FixtureDirectory.Delete(parent.FullName);
        }
    }
}
