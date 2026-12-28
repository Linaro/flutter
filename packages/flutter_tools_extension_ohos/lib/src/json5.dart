/// Blanks out the comments in [json5], so that a pattern can't match a setting
/// that is commented out. Everything else keeps its place.
String withoutJson5Comments(String json5) => json5.replaceAllMapped(
  // Strings come first: "https://..." has no comment in it.
  RegExp(r'''("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|//[^\n]*|/\*[\s\S]*?\*/'''),
  (Match match) =>
      match.group(1) ?? match.group(0)!.replaceAll(RegExp('[^\n]'), ' '),
);
