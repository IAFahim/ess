using System.Text.RegularExpressions;

namespace Ess;

internal readonly record struct StructConversion(bool Succeeded, string Text, string Problem);

internal sealed partial class StructConverter
{
    public const string ConvertedNote = "// Converted from a class to a struct by ess so it is unmanaged data (Unity ECS, Burst). Pass it by ref.";

    private const string VarsInitializer = "public Vars vars = new Vars();";
    private const string VarsField = "public Vars vars;";

    public StructConversion Convert(string generatedText)
    {
        if (generatedText.Contains(ConvertedNote, StringComparison.Ordinal))
        {
            return new StructConversion(true, generatedText, "");
        }

        if (FileScopedNamespace().IsMatch(generatedText))
        {
            return Failed("NameSpace in the diagram ends with \";\". Unity needs the braces form. Remove the \";\".");
        }

        var classDeclarations = ClassDeclaration().Matches(generatedText);
        if (classDeclarations.Count != 1)
        {
            return Failed($"Expected exactly one state machine class, found {classDeclarations.Count}.");
        }

        if (!generatedText.Contains(VarsInitializer, StringComparison.Ordinal))
        {
            return Failed($"Did not find \"{VarsInitializer}\" in the generated code.");
        }

        var machineName = classDeclarations[0].Groups["name"].Value;
        var asStruct = ClassDeclaration().Replace(generatedText, "${indent}public partial struct ${name}${bases}", 1);
        var withoutInitializer = asStruct.Replace(VarsInitializer, VarsField, StringComparison.Ordinal);

        var lineEnding = generatedText.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
        var converted = FinishConversion(withoutInitializer, machineName, lineEnding);
        if (converted is null)
        {
            return Failed($"The constructor of {machineName} has code in it. A struct cannot have one, move that code into Start.");
        }

        return new StructConversion(true, converted, "");
    }

    private static string? FinishConversion(string text, string machineName, string lineEnding)
    {
        var code = text.AsSpan();
        var constructor = $"public {machineName}()";
        var lines = code.Split('\n');
        Range previous = default;
        while (lines.MoveNext())
        {
            var current = lines.Current;
            if (!code[current].Trim().SequenceEqual(constructor))
            {
                previous = current;
                continue;
            }

            var first = code[previous].TrimStart().StartsWith("//", StringComparison.Ordinal)
                ? previous.Start.Value
                : current.Start.Value;
            if (!lines.MoveNext() || !code[lines.Current].Trim().SequenceEqual("{")
                || !lines.MoveNext() || !code[lines.Current].Trim().SequenceEqual("}"))
            {
                return null;
            }

            var hasSuffix = lines.MoveNext();
            if (hasSuffix && code[lines.Current].Trim().IsEmpty)
            {
                hasSuffix = lines.MoveNext();
            }

            var suffix = hasSuffix ? code[lines.Current.Start.Value..] : default;
            if (!hasSuffix && first > 0)
            {
                first--;
            }

            return string.Concat(ConvertedNote.AsSpan(), lineEnding.AsSpan(), code[..first], suffix);
        }

        return string.Concat(ConvertedNote, lineEnding, text);
    }

    private static StructConversion Failed(string problem) => new(false, "", problem);

    [GeneratedRegex(@"^namespace\s+[\w.]+\s*;", RegexOptions.Multiline)]
    private static partial Regex FileScopedNamespace();

    [GeneratedRegex(@"^(?<indent>[ \t]*)public (?:partial )?class (?<name>\w+)(?<bases>[^\r\n{]*)", RegexOptions.Multiline)]
    private static partial Regex ClassDeclaration();
}
